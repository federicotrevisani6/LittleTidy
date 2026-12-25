import Foundation
import LittleTidyCore
import AppKit
import Combine
import Observation

@MainActor
@Observable
final class ReviewSearchState {
    var text = ""
}

@MainActor
@Observable
final class ScanReviewStore {
    var selectedSection: SidebarSection = .smartCare
    var isScanning = false
    var hasCompletedScan = false
    var scanDidFail = false
    var progress: Double = 0
    var scanPhase = "Ready"
    var currentScanLocation: String?
    var currentRootIndex = 0
    var rootCount = 0
    var scannedFiles = 0
    var scannedBytes: Int64 = 0
    var skippedItems = 0
    var permissionErrors = 0
    var fullDiskAccessSnapshot: FullDiskAccessSnapshot = .noneConfirmed()
    var isFullDiskAccessGranted = false
    var scanIssues: [ScanIssue] = []
    var statusMessage = "Ready"
    var permissionReadinessItems: [PermissionReadinessItem] = []
    var scanRoots: [URL] {
        didSet {
            scanRootsRevision += 1
            refreshPermissionReadiness()
        }
    }
    var scanRootsRevision = 0
    var appRoots: [URL] {
        didSet { refreshPermissionReadiness() }
    }
    var includeHiddenFiles = false {
        didSet { persistScanPreferences() }
    }
    var includeSystemFolders = false {
        didSet {
            persistScanPreferences()
            refreshPermissionReadiness()
        }
    }
    var includeCaches = true {
        didSet { persistScanPreferences() }
    }
    var includeRelatedAppData = false {
        didSet {
            persistScanPreferences()
            cleanupResultMessage = nil
            cleanupReportItems = []
        }
    }
    var enableTrashWatcher = true {
        didSet {
            persistScanPreferences()
            updateTrashWatcherState()
        }
    }
    var pendingUninstallEvent: AppUninstallEvent?
    var minimumDuplicateSize: Int64 = 1_000_000 {
        didSet { persistScanPreferences() }
    }
    var largeFileThreshold: Int64 = 500_000_000 {
        didSet { persistScanPreferences() }
    }
    var duplicateKeepStrategy: DuplicateKeepStrategy = .smart
    var allowPermanentDeletion: Bool = false {
        didSet { persistScanPreferences() }
    }
    var deletionMode: DeletionMode = .moveToTrash {
        didSet { persistScanPreferences() }
    }
    var items: [ReviewItem]
    var folderUsage: [FolderUsage] = []
    var cleanupErrorMessage: String?
    var cleanupResultMessage: String?
    var cleanupReportItems: [CleanupReportItem] = []
    var cleanupHistory: [CleanupHistoryEntry] = []
    var isCleaning = false
    var reviewSortOption: ReviewSortOption = .largestFirst
    @ObservationIgnored let reviewSearch = ReviewSearchState()
    var reviewSearchText: String {
        get { reviewSearch.text }
        set { reviewSearch.text = newValue }
    }
    var reviewFilterScope: ReviewFilterScope = .all
    var selectedInspectorItemID: ReviewItem.ID?
    var cleanupReportFilter: CleanupReportFilter = .all
    var manualReviewConfirmed = false
    var bulkSelectionUndoMessage: String?
    var developerStorageInventory: DeveloperStorageInventory = .empty
    var isScanningDeveloperStorage = false
    var developerStorageErrorMessage: String?
    var selectedDeveloperStorageItemIDs: Set<String> = []
    var isCleaningDeveloperStorage = false
    var developerCleanupResult: DeveloperStorageCleanupResult?
    private(set) var isXcodeRunning = false
    private(set) var isReleasingSnapshotSpace = false
    var snapshotReleaseResult: LocalSnapshotReleaseResult?
    var snapshotReleaseErrorMessage: String?
    // Smart Care: the Trash card.
    var trashPreview: TrashEmptyPreview?
    var trashNeedsAccess = false
    var isEmptyingTrash = false
    var trashEmptyResult: TrashEmptyResult?
    /// Where LittleTidy's last cleanup put items in the Trash: the user's undo.
    var lastCleanupTrashPaths: Set<String> = []
    // Smart Care: "Clean all safe".
    var cleanAllPlan: SmartCareCleanPlan?
    var cleanAllResult: DeveloperStorageCleanupResult?
    var cleanAllSummary: CleanupSummary?
    var restoreResult: TrashRestoreResult?
    var isRestoring = false
    // Smart Care: installers, iOS backups and Mail attachments.
    var everydayResults: [EverydaySpaceKind: EverydayScanResult] = [:]
    var isScanningEveryday = false
    var everydayReviewKind: EverydaySpaceKind?
    var everydaySelection: Set<String> = []
    // Smart Care: login and background items (launchd).
    var startupItems: [StartupItem] = []
    var startupAccessIssues: [String] = []
    var isScanningStartupItems = false
    var showStartupItems = false
    var startupMessage: String?
    var changingStartupItemID: String?
    // Permissions guide.
    var showPermissionGuide = false

    @ObservationIgnored private var scanTask: Task<Void, Never>?
    /// Bumped on every start and cancel. A scan that is no longer the current
    /// one must not touch the state of the scan that replaced it.
    @ObservationIgnored private var scanGeneration = 0
    @ObservationIgnored private var developerStorageTask: Task<Void, Never>?
    /// Lets a cancelled developer scan know a newer one has taken over, so it
    /// does not mark the scan as finished while the new one is still running.
    @ObservationIgnored private var developerScanGeneration = 0
    @ObservationIgnored private var previousSelectionSnapshot: [SelectionSnapshot]?
    @ObservationIgnored private let trashPlanBuilder: TrashPlanBuilder
    @ObservationIgnored private let trashExecutor: TrashExecutor
    @ObservationIgnored private let folderBookmarkStore: FolderBookmarkStore
    @ObservationIgnored private let scanPreferencesStore: ScanPreferencesStore
    @ObservationIgnored private let cleanupHistoryStore: CleanupHistoryStore
    @ObservationIgnored private let trashWatcher: AppTrashWatcher
    @ObservationIgnored private let installedApps: InstalledAppCheck
    nonisolated static let systemInstalledApps = InstalledAppCheck { bundleID in
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
    }
    @ObservationIgnored private var preferencesSubscription: AnyCancellable?

    init(
        items: [ReviewItem] = [],
        scanRoots: [URL]? = nil,
        appRoots: [URL]? = nil,
        folderBookmarkStore: FolderBookmarkStore = .shared,
        scanPreferencesStore: ScanPreferencesStore = .shared,
        cleanupHistoryStore: CleanupHistoryStore = .shared,
        trashPlanBuilder: TrashPlanBuilder = TrashPlanBuilder(),
        trashExecutor: TrashExecutor = TrashExecutor(),
        automaticallyScanDeveloperStorage: Bool = true,
        installedApps: InstalledAppCheck = ScanReviewStore.systemInstalledApps,
        trashWatcher: AppTrashWatcher? = nil
    ) {
        self.items = items
        self.folderBookmarkStore = folderBookmarkStore
        self.scanPreferencesStore = scanPreferencesStore
        self.cleanupHistoryStore = cleanupHistoryStore
        if ProcessInfo.processInfo.environment["LITTLE_TIDY_FIXTURE_ROOT"] != nil {
            let fixture = Self.qaFixtureRoot()
            self.scanRoots = scanRoots ?? [fixture]
            self.appRoots = appRoots ?? [fixture.appendingPathComponent("Applications", isDirectory: true)]
        } else {
            self.scanRoots = scanRoots ?? folderBookmarkStore.restoredScanRoots(fallback: Self.defaultScanRoots())
            self.appRoots = appRoots ?? folderBookmarkStore.restoredAppRoots(fallback: Self.defaultApplicationRoots())
        }
        self.trashPlanBuilder = trashPlanBuilder
        self.trashExecutor = trashExecutor

        self.installedApps = installedApps
        self.trashWatcher = trashWatcher ?? AppTrashWatcher(installedApps: installedApps)

        let preferences = scanPreferencesStore.load()
        self.includeHiddenFiles = preferences.includeHiddenFiles
        self.includeSystemFolders = preferences.includeSystemFolders
        self.includeCaches = preferences.includeCaches
        self.includeRelatedAppData = preferences.includeRelatedAppData
        self.enableTrashWatcher = preferences.enableTrashWatcher
        self.minimumDuplicateSize = preferences.minimumDuplicateSize
        self.largeFileThreshold = preferences.largeFileThreshold
        self.allowPermanentDeletion = preferences.allowPermanentDeletion
        self.deletionMode = preferences.deletionMode
        self.cleanupHistory = cleanupHistoryStore.load()
        refreshXcodeRunningState()
        refreshPermissionReadiness(probeFullDiskAccess: true)
        updateTrashWatcherState()
        setupNotificationHandling()
        observeExternalPreferenceChanges()
        if automaticallyScanDeveloperStorage {
            Task { [weak self] in
                self?.refreshDeveloperStorage()
            }
        }
    }

    deinit {
        scanTask?.cancel()
        developerStorageTask?.cancel()
        trashWatcher.stop()
    }

    var selectedItems: [ReviewItem] {
        items.filter { isItemSelected($0) }
    }

    var recommendedDeveloperBytes: Int64 {
        developerStorageInventory.bytes(for: .recommended)
    }

    /// What the recommended items are guaranteed to free once APFS clones are
    /// accounted for. Equal to `recommendedDeveloperBytes` when nothing is cloned.
    var recommendedDeveloperGuaranteedBytes: Int64 {
        developerStorageInventory.guaranteedReclaimableBytes(for: .recommended)
    }

    /// Recommended bytes a Time Machine local snapshot is holding, when that
    /// explains a meaningful gap between found and immediately freed space.
    var recommendedDeveloperBytesHeldBySnapshot: Int64? {
        guard developerStorageInventory.latestLocalSnapshotAt != nil else { return nil }
        let held = recommendedDeveloperBytes - recommendedDeveloperGuaranteedBytes
        return held >= max(100_000_000, recommendedDeveloperBytes / 10) ? held : nil
    }

    /// What recommended developer cleanup gives back once any local snapshot
    /// is released. Used for summary totals outside Developer Storage, where
    /// allocated size would overstate cloned devices.
    var recommendedDeveloperReclaimableBytes: Int64 {
        developerStorageInventory.eventuallyReclaimableBytes(for: .recommended)
    }

    var reviewDeveloperBytes: Int64 {
        developerStorageInventory.bytes(for: .review)
    }

    var protectedDeveloperBytes: Int64 {
        developerStorageInventory.bytes(for: .protected)
    }

    var unclassifiedDeveloperBytes: Int64 {
        developerStorageInventory.bytes(for: .unclassified)
    }

    var totalDeveloperBytes: Int64 {
        developerStorageInventory.items.reduce(0) { $0 + $1.bytes }
    }

    var selectedDeveloperStorageItems: [DeveloperStorageItem] {
        developerStorageInventory.items.filter { selectedDeveloperStorageItemIDs.contains($0.id) }
    }

    var selectedDeveloperStorageBytes: Int64 {
        selectedDeveloperStorageItems.reduce(0) { $0 + $1.bytes }
    }

    var selectedDeveloperStorageGuaranteedBytes: Int64 {
        selectedDeveloperStorageItems.reduce(0) { $0 + $1.guaranteedReclaimableBytes }
    }

    /// Selected items a running Xcode would block outright.
    var selectedDeveloperStorageItemsWaitingForXcode: Int {
        selectedDeveloperStorageItems.count { $0.xcodeActivityRule == .requiresXcodeQuit }
    }

    var selectedDeveloperStorageHasIrreversibleOperations: Bool {
        // In permanent-delete mode even Trash-mechanism items cannot be restored.
        if deletionMode == .permanentDelete, !selectedDeveloperStorageItems.isEmpty { return true }
        return selectedDeveloperStorageItems.contains {
            $0.cleanupMechanism == .simctl
                || $0.cleanupMechanism == .xcodeManaged
                || $0.cleanupMechanism == .homebrewCleanup
                || $0.cleanupMechanism == .homebrewAutoremove
                || $0.recoverability == .irreversible
                || $0.recoverability == .reinstallable
        }
    }

    var resettableSimulatorDevices: [DeveloperStorageItem] {
        developerItems(for: .simulatorDevices).filter(\.canResetSimulator)
    }

    func developerItems(for category: DeveloperStorageCategory) -> [DeveloperStorageItem] {
        developerStorageInventory.items
            .filter { $0.category == category }
            .sorted { $0.bytes > $1.bytes }
    }

    func canSelectDeveloperStorageItem(_ item: DeveloperStorageItem) -> Bool {
        item.isUserSelectable
    }

    func isDeveloperStorageItemSelected(_ item: DeveloperStorageItem) -> Bool {
        selectedDeveloperStorageItemIDs.contains(item.id)
    }

    func toggleDeveloperStorageItem(_ item: DeveloperStorageItem) {
        setDeveloperStorageItemSelection(item, isSelected: !isDeveloperStorageItemSelected(item))
    }

    func setDeveloperStorageItemSelection(_ item: DeveloperStorageItem, isSelected: Bool) {
        guard canSelectDeveloperStorageItem(item), !isCleaningDeveloperStorage else { return }
        if isSelected {
            selectedDeveloperStorageItemIDs.insert(item.id)
        } else {
            selectedDeveloperStorageItemIDs.remove(item.id)
        }
        developerCleanupResult = nil
    }

    func refreshDeveloperStorage() {
        developerStorageTask?.cancel()
        developerScanGeneration += 1
        let generation = developerScanGeneration
        isScanningDeveloperStorage = true
        developerStorageErrorMessage = nil

        developerStorageTask = Task { [weak self] in
            do {
                let inventory = try await DeveloperStorageAnalyzer().analyze()
                try Task.checkCancellation()
                self?.developerStorageInventory = inventory
                self?.selectedDeveloperStorageItemIDs = Set(
                    inventory.items
                        .filter { $0.recommendation == .recommended }
                        .filter { [.trash, .simctl, .homebrewCleanup].contains($0.cleanupMechanism) }
                        // Empty items (for example XCTest clones whose folder is
                        // already gone) stay selectable but are not preselected.
                        .filter { $0.bytes > 0 }
                        .map(\.id)
                )
                self?.isScanningDeveloperStorage = false
                self?.developerStorageErrorMessage = nil
            } catch is CancellationError {
                if self?.developerScanGeneration == generation { self?.isScanningDeveloperStorage = false }
            } catch {
                guard self?.developerScanGeneration == generation else { return }
                self?.isScanningDeveloperStorage = false
                self?.developerStorageErrorMessage = error.localizedDescription
            }
        }
    }

    func executeDeveloperStorageCleanup() {
        let selected = selectedDeveloperStorageItems
        guard !selected.isEmpty, !isCleaningDeveloperStorage else { return }
        // The executor rechecks Xcode before each item and skips anything a
        // running Xcode still uses, so cleanup no longer stops here.
        refreshXcodeRunningState()
        isCleaningDeveloperStorage = true
        developerCleanupResult = nil
        let mode = deletionMode

        Task { [weak self] in
            let result = await DeveloperStorageCleanupExecutor().execute(items: selected, deletionMode: mode)
            self?.removeCleanedDeveloperItems(result)
            self?.developerCleanupResult = result
            self?.snapshotReleaseResult = nil
            self?.snapshotReleaseErrorMessage = nil
            self?.isCleaningDeveloperStorage = false
            self?.selectedDeveloperStorageItemIDs = []
            self?.refreshDeveloperStorage()
        }
    }

    func resetSimulatorDevices(_ items: [DeveloperStorageItem]) {
        let resettable = items.filter(\.canResetSimulator)
        guard !resettable.isEmpty, !isCleaningDeveloperStorage else { return }
        refreshXcodeRunningState()
        isCleaningDeveloperStorage = true
        developerCleanupResult = nil

        Task { [weak self] in
            let result = await DeveloperStorageCleanupExecutor().resetSimulatorDevices(items: resettable)
            self?.developerCleanupResult = result
            self?.snapshotReleaseResult = nil
            self?.snapshotReleaseErrorMessage = nil
            self?.isCleaningDeveloperStorage = false
            self?.refreshDeveloperStorage()
        }
    }

    /// Space the last cleanup removed that a local snapshot still holds,
    /// including Trash contents, which only count once the Trash is emptied.
    /// Offered only after a cleanup: releasing earlier would thin snapshots
    /// for data that is still in use.
    var snapshotReleasableBytes: Int64? {
        guard developerStorageInventory.latestLocalSnapshotAt != nil,
              snapshotReleaseResult == nil,
              let result = developerCleanupResult,
              let notYetFreed = result.bytesNotYetFreed else {
            return nil
        }
        let bytes = notYetFreed + result.bytesInTrash
        return bytes >= 100_000_000 ? bytes : nil
    }

    func releaseSnapshotSpace() {
        guard let bytes = snapshotReleasableBytes, !isReleasingSnapshotSpace else { return }
        isReleasingSnapshotSpace = true
        snapshotReleaseErrorMessage = nil
        Task { [weak self] in
            do {
                let result = try await LocalSnapshotReleaser().release(bytes: bytes)
                self?.snapshotReleaseResult = result
            } catch {
                self?.snapshotReleaseErrorMessage = "macOS did not release the snapshot space: \(error.localizedDescription)"
            }
            self?.isReleasingSnapshotSpace = false
            self?.refreshDeveloperStorage()
        }
    }

    /// Drops removed items right away, so the list does not show them with
    /// their old sizes while the follow-up rescan runs.
    func removeCleanedDeveloperItems(_ result: DeveloperStorageCleanupResult) {
        let removedIDs = Set(result.items.filter { $0.status == .removed }.map(\.itemID))
        guard !removedIDs.isEmpty else { return }
        let inventory = developerStorageInventory
        developerStorageInventory = DeveloperStorageInventory(
            scannedAt: inventory.scannedAt,
            items: inventory.items.filter { !removedIDs.contains($0.id) },
            accessIssues: inventory.accessIssues,
            simulatorToolAvailable: inventory.simulatorToolAvailable,
            latestLocalSnapshotAt: inventory.latestLocalSnapshotAt
        )
    }

    func refreshXcodeRunningState() {
        isXcodeRunning = !NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.dt.Xcode"
        ).isEmpty
    }

    func updateTrashWatcherState() {
        if enableTrashWatcher {
            trashWatcher.start { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard event.totalLeftoverBytes > 0 else { return }
                    self.pendingUninstallEvent = event
                    AppUninstallNotificationManager.shared.postNotification(for: event)
                }
            }
        } else {
            trashWatcher.stop()
        }
    }

    private func setupNotificationHandling() {
        AppUninstallNotificationManager.shared.onOpenLeftoverReview = { [weak self] bundleID in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let installedApps = self.installedApps
                let isInstalled = await Task.detached { installedApps.isInstalled(bundleID) }.value
                if isInstalled {
                    self.keepLeftovers(bundleID: bundleID, reason: "is installed again")
                } else if self.pendingUninstallEvent?.bundleIdentifier != bundleID {
                    let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
                    let leftovers = AppUsageAnalyzer(homeDirectory: FileManager.default.homeDirectoryForCurrentUser).relatedAppData(bundleIdentifier: bundleID)
                    if !leftovers.isEmpty {
                        self.pendingUninstallEvent = AppUninstallEvent(
                            appURL: trashURL,
                            bundleIdentifier: bundleID,
                            displayName: bundleID.components(separatedBy: ".").last ?? bundleID,
                            version: nil,
                            appSizeBytes: 0,
                            leftovers: leftovers
                        )
                    }
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshPermissionReadiness()
            }
        }
    }

    func executeLeftoverCleanup(for event: AppUninstallEvent, selectedLeftovers: [RelatedAppData]) {
        guard !selectedLeftovers.isEmpty else {
            pendingUninstallEvent = nil
            return
        }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: event.bundleIdentifier).isEmpty else {
            keepLeftovers(bundleID: event.bundleIdentifier, name: event.displayName, reason: "is still open")
            return
        }

        let plan = TrashPlan(items: selectedLeftovers.map { leftover in
            TrashPlanItem(
                sourceURL: leftover.url,
                bytes: leftover.sizeBytes,
                category: .unusedApp,
                reason: "Leftover data from \(event.displayName)"
            )
        })

        isCleaning = true
        Task { [weak self] in
            guard let self else { return }
            let trashExecutor = self.trashExecutor
            let installedApps = self.installedApps
            // The prompt can stay open for hours: the app may be back by now.
            // An app dropped on the window is a deliberate choice, installed or not.
            let cameFromTrash = InstalledAppCheck.isInTrash(event.appURL)
            let result: TrashExecutionResult? = await Task.detached(priority: .userInitiated) {
                if cameFromTrash, installedApps.isInstalled(event.bundleIdentifier) { return nil }
                return await trashExecutor.execute(plan)
            }.value

            self.isCleaning = false
            guard let result else {
                self.keepLeftovers(bundleID: event.bundleIdentifier, name: event.displayName, reason: "is installed again")
                return
            }
            self.pendingUninstallEvent = nil
            let newReportItems = self.cleanupReportItems(from: result, plan: plan)
            self.cleanupReportItems.append(contentsOf: newReportItems)
            self.recordCleanupHistory(from: newReportItems)
            self.cleanupResultMessage = "Moved \(counted(result.trashed.count, "leftover file")) for \(event.displayName) to Trash."
            self.statusMessage = "Leftover cleanup complete"
        }
    }

    /// Says why nothing was removed, in the screen that shows cleanup results.
    private func keepLeftovers(bundleID: String, name: String? = nil, reason: String) {
        pendingUninstallEvent = nil
        cleanupResultMessage = nil
        cleanupErrorMessage = "\(name ?? bundleID) \(reason), so its data was kept."
        selectedSection = .cleanupPlan
    }

    func applyDuplicateKeepStrategy(_ strategy: DuplicateKeepStrategy) {
        duplicateKeepStrategy = strategy
        previousSelectionSnapshot = items.map(SelectionSnapshot.init(item:))

        let duplicateAnalyzer = DuplicateAnalyzer()
        for index in items.indices where items[index].category == .duplicate {
            let copies = items[index].duplicateCopies
            let dummyRecords = copies.map { copy in
                FileRecord(
                    url: copy.url,
                    fileSize: copy.bytes,
                    creationDate: (try? copy.url.resourceValues(forKeys: [.creationDateKey]))?.creationDate,
                    modificationDate: (try? copy.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                )
            }
            if let keepFile = duplicateAnalyzer.chooseRecommendedKeep(from: dummyRecords, strategy: strategy) {
                for copyIndex in items[index].duplicateCopies.indices {
                    let isKeep = items[index].duplicateCopies[copyIndex].url.standardizedFileURL.path == keepFile.url.standardizedFileURL.path
                    items[index].duplicateCopies[copyIndex] = DuplicateCopyReview(
                        url: items[index].duplicateCopies[copyIndex].url,
                        bytes: items[index].duplicateCopies[copyIndex].bytes,
                        isRecommendedKeep: isKeep,
                        isSelected: !isKeep
                    )
                }
                items[index].isSelected = items[index].duplicateCopies.contains { $0.isSelected && !$0.isRecommendedKeep }
            }
        }
        cleanupErrorMessage = nil
        cleanupResultMessage = nil
        cleanupReportItems = []
        bulkSelectionUndoMessage = "Duplicate keep strategy set to: \(strategy.title)"
    }

    func handleDroppedURLs(_ urls: [URL]) {
        let appURLs = urls.filter { $0.pathExtension.lowercased() == "app" }
        let folderURLs = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true && $0.pathExtension.lowercased() != "app" }

        if let firstApp = appURLs.first {
            let appAnalyzer = AppUsageAnalyzer(homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
            let infoPlistURL = firstApp.appendingPathComponent("Contents/Info.plist")
            let info = NSDictionary(contentsOf: infoPlistURL) as? [String: Any]
            let bundleID = info?["CFBundleIdentifier"] as? String ?? firstApp.deletingPathExtension().lastPathComponent
            let displayName = info?["CFBundleDisplayName"] as? String ?? info?["CFBundleName"] as? String ?? firstApp.deletingPathExtension().lastPathComponent
            let version = info?["CFBundleShortVersionString"] as? String
            let leftovers = appAnalyzer.relatedAppData(bundleIdentifier: bundleID)

            self.pendingUninstallEvent = AppUninstallEvent(
                appURL: firstApp,
                bundleIdentifier: bundleID,
                displayName: displayName,
                version: version,
                appSizeBytes: 0,
                leftovers: leftovers
            )
            return
        }

        if !folderURLs.isEmpty {
            let merged = scanRoots + folderURLs
            scanRoots = Array(Dictionary(grouping: merged, by: { $0.standardizedFileURL.path }).compactMap { $0.value.first })
            persistApprovedFolders()
            startOrCancelScan()
        }
    }

    var selectedBytes: Int64 {
        selectedItems.reduce(0) { $0 + selectedBytesForItem($1) }
    }

    var selectedFilesystemEntryCount: Int {
        selectedItems.reduce(0) { $0 + selectedPlannedURLs(for: $1).count }
    }

    var selectedNeedsManualReview: Bool {
        selectedItems.contains { $0.confidence != .high }
    }

    var selectedRiskBreakdown: [(ReviewRisk, Int, Int64)] {
        ReviewRisk.allCases.compactMap { risk in
            let matchingItems = selectedItems.filter { ReviewRisk.risk(for: $0.confidence) == risk }
            guard !matchingItems.isEmpty else { return nil }
            let bytes = matchingItems.reduce(Int64(0)) { $0 + selectedBytesForItem($1) }
            return (risk, matchingItems.count, bytes)
        }
    }

    var selectedCategoryBreakdown: [(CleanupCategory, Int, Int64)] {
        Self.cleanupCategoryOrder.compactMap { category in
            let categoryItems = selectedItems.filter { $0.category == category }
            guard !categoryItems.isEmpty else { return nil }
            return (category, categoryItems.count, selectedBytes(for: category))
        }
    }

    func selectedBytes(for category: CleanupCategory) -> Int64 {
        selectedItems
            .filter { $0.category == category }
            .reduce(0) { $0 + selectedBytesForItem($1) }
    }

    func selectedCount(for category: CleanupCategory) -> Int {
        selectedItems.count { $0.category == category }
    }

    func selectedEntryCount(for item: ReviewItem) -> Int {
        selectedPlannedURLs(for: item).count
    }

    func selectedBytes(for item: ReviewItem) -> Int64 {
        selectedBytesForItem(item)
    }

    func plannedURLs(for item: ReviewItem) -> [URL] {
        if item.duplicateCopies.isEmpty {
            return item.plannedURLs + includedRelatedURLs(for: item)
        }
        return item.duplicateCopies
            .filter { !$0.isRecommendedKeep }
            .map(\.url)
    }

    func visibleReviewItems(from items: [ReviewItem]) -> [ReviewItem] {
        items.filter { item in
            matchesReviewScope(item) && matchesReviewSearch(item)
        }
    }

    func selectedBytes(in items: [ReviewItem]) -> Int64 {
        items.reduce(Int64(0)) { total, item in
            total + selectedBytesForItem(item)
        }
    }

    func selectedCount(in items: [ReviewItem]) -> Int {
        items.count(where: isItemSelected)
    }

    /// What the Cleanup Plan needs to know, read from memory only. Checking it
    /// against the disk is `CleanupPlanRequest.validate()`, off the main thread.
    var cleanupPlanRequest: CleanupPlanRequest {
        let selected = isScanning || isCleaning ? [] : selectedItems
        return CleanupPlanRequest(
            isScanning: isScanning,
            isCleaning: isCleaning,
            urls: selected.flatMap { selectedPlannedURLs(for: $0) },
            approvedRoots: selected.isEmpty ? [] : approvedCleanupRootCandidates(),
            hasSelection: !selected.isEmpty,
            warnings: cleanupPlanWarnings(for: selected)
        )
    }

    var hasPermissionWarnings: Bool {
        permissionReadinessItems.contains { $0.severity == .warning }
    }

    func items(for category: CleanupCategory) -> [ReviewItem] {
        sortedItems(items.filter { $0.category == category })
    }

    func reclaimableBytes(for category: CleanupCategory) -> Int64 {
        items(for: category).reduce(0) { $0 + reclaimableBytes(for: $1) }
    }

    var suggestedSelectionPreview: BulkSelectionPreview {
        bulkSelectionPreview(for: .suggestedWithoutCaches)
    }

    var reviewedCachesSelectionPreview: BulkSelectionPreview {
        bulkSelectionPreview(for: .reviewedCaches)
    }

    func toggleSelection(for item: ReviewItem) {
        setSelection(for: item, isSelected: !isItemSelected(item))
    }

    func setSelection(for item: ReviewItem, isSelected: Bool) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else {
            return
        }
        if items[index].duplicateCopies.isEmpty {
            items[index].isSelected = isSelected
        } else {
            for copyIndex in items[index].duplicateCopies.indices where !items[index].duplicateCopies[copyIndex].isRecommendedKeep {
                items[index].duplicateCopies[copyIndex].isSelected = isSelected
            }
            items[index].isSelected = isSelected
        }
        cleanupErrorMessage = nil
        cleanupResultMessage = nil
        cleanupReportItems = []
        manualReviewConfirmed = false
        bulkSelectionUndoMessage = nil
    }

    func toggleDuplicateCopy(for item: ReviewItem, copy: DuplicateCopyReview) {
        setDuplicateCopySelection(item: item, copy: copy, isSelected: !copy.isSelected)
    }

    func setDuplicateCopySelection(item: ReviewItem, copy: DuplicateCopyReview, isSelected: Bool) {
        guard let itemIndex = items.firstIndex(where: { $0.id == item.id }),
              let copyIndex = items[itemIndex].duplicateCopies.firstIndex(where: { $0.id == copy.id }),
              !items[itemIndex].duplicateCopies[copyIndex].isRecommendedKeep else {
            return
        }

        items[itemIndex].duplicateCopies[copyIndex].isSelected = isSelected
        items[itemIndex].isSelected = items[itemIndex].duplicateCopies.contains { $0.isSelected && !$0.isRecommendedKeep }
        cleanupErrorMessage = nil
        cleanupResultMessage = nil
        cleanupReportItems = []
        manualReviewConfirmed = false
        bulkSelectionUndoMessage = nil
    }

    func selectSuggested() {
        applyBulkSelection(.suggestedWithoutCaches)
    }

    /// Pre-selects high-confidence, non-cache items right after a scan so the
    /// "safe" cleanup is ready in one click. Unlike `applyBulkSelection`, this is
    /// the implicit default state, so it does not arm the undo banner.
    private func preselectSafeItems() {
        for index in items.indices {
            let shouldSelect = shouldSelectItem(items[index], for: .suggestedWithoutCaches)
            if !items[index].duplicateCopies.isEmpty {
                for copyIndex in items[index].duplicateCopies.indices {
                    items[index].duplicateCopies[copyIndex].isSelected = shouldSelect && !items[index].duplicateCopies[copyIndex].isRecommendedKeep
                }
                items[index].isSelected = items[index].duplicateCopies.contains { $0.isSelected && !$0.isRecommendedKeep }
            } else {
                items[index].isSelected = shouldSelect
            }
        }
    }

    func clearSelection() {
        previousSelectionSnapshot = items.map(SelectionSnapshot.init(item:))
        for index in items.indices {
            items[index].isSelected = false
            for copyIndex in items[index].duplicateCopies.indices {
                items[index].duplicateCopies[copyIndex].isSelected = false
            }
        }
        cleanupErrorMessage = nil
        cleanupResultMessage = nil
        cleanupReportItems = []
        manualReviewConfirmed = false
        bulkSelectionUndoMessage = "Selection cleared"
    }

    func applyBulkSelection(_ mode: BulkSelectionMode) {
        previousSelectionSnapshot = items.map(SelectionSnapshot.init(item:))
        for index in items.indices {
            let shouldSelect = shouldSelectItem(items[index], for: mode)

            if !items[index].duplicateCopies.isEmpty {
                for copyIndex in items[index].duplicateCopies.indices {
                    items[index].duplicateCopies[copyIndex].isSelected = shouldSelect && !items[index].duplicateCopies[copyIndex].isRecommendedKeep
                }
                items[index].isSelected = items[index].duplicateCopies.contains { $0.isSelected && !$0.isRecommendedKeep }
            } else if mode == .reviewedCaches {
                if items[index].category == .cache {
                    items[index].isSelected = shouldSelect
                }
            } else {
                items[index].isSelected = shouldSelect
            }
        }
        cleanupErrorMessage = nil
        cleanupResultMessage = nil
        cleanupReportItems = []
        manualReviewConfirmed = false
        let preview = bulkSelectionPreview(for: mode)
        bulkSelectionUndoMessage = "\(counted(preview.itemCount, "item")) selected"
    }

    func selectHighConfidence(in visibleItems: [ReviewItem]) {
        applyVisibleSelection(visibleItems, shouldSelect: { item in
            item.confidence == .high && item.category != .cache
        }, messagePrefix: "High-confidence")
    }

    func selectVisibleReviewedItems(_ visibleItems: [ReviewItem], includeCaches: Bool = false) {
        applyVisibleSelection(visibleItems, shouldSelect: { item in
            item.confidence == .high && (includeCaches || item.category != .cache)
        }, messagePrefix: "Visible")
    }

    func deselectVisibleItems(_ visibleItems: [ReviewItem]) {
        applyVisibleSelection(visibleItems, shouldSelect: { _ in false }, messagePrefix: "Visible", isDeselecting: true)
    }

    func filteredCleanupReportItems() -> [CleanupReportItem] {
        cleanupReportItems.filter { item in
            switch cleanupReportFilter {
            case .all:
                return true
            case .moved:
                return item.status == .moved || item.status == .deleted
            case .skipped:
                return item.status == .skipped
            case .failed:
                return item.status.isStillThere
            }
        }
    }

    func undoBulkSelection() {
        guard let snapshot = previousSelectionSnapshot else {
            return
        }

        for index in items.indices {
            guard let saved = snapshot.first(where: { $0.itemID == items[index].id }) else {
                continue
            }
            items[index].isSelected = saved.isSelected
            for copyIndex in items[index].duplicateCopies.indices {
                let copyID = items[index].duplicateCopies[copyIndex].id
                if let wasSelected = saved.duplicateCopySelections[copyID] {
                    items[index].duplicateCopies[copyIndex].isSelected = wasSelected
                }
            }
        }

        previousSelectionSnapshot = nil
        bulkSelectionUndoMessage = nil
        cleanupErrorMessage = nil
        cleanupResultMessage = nil
        cleanupReportItems = []
        manualReviewConfirmed = false
    }

#if DEBUG
    func useFixtureSettings() {
        let fixture = Self.qaFixtureRoot()
        scanRoots = [fixture]
        appRoots = [fixture.appendingPathComponent("Applications", isDirectory: true)]
        persistApprovedFolders()
        minimumDuplicateSize = 1_000_000
        largeFileThreshold = 1_000_000
        includeHiddenFiles = false
        includeSystemFolders = false
        statusMessage = "Fixture QA settings loaded"
    }
#endif

    func resetScanSettings() {
        scanRoots = Self.defaultScanRoots()
        appRoots = Self.defaultApplicationRoots()
        folderBookmarkStore.clear()
        scanPreferencesStore.reset()
        minimumDuplicateSize = 1_000_000
        largeFileThreshold = 500_000_000
        includeHiddenFiles = false
        includeSystemFolders = false
        includeCaches = true
        includeRelatedAppData = false
        enableTrashWatcher = true
        allowPermanentDeletion = false
        deletionMode = .moveToTrash
        statusMessage = "Default scan settings restored"
    }

    func revealInFinder(_ item: ReviewItem) {
        guard let url = selectedPlannedURLs(for: item).first ?? item.plannedURLs.first ?? item.duplicateCopies.first?.url else {
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openFirstPlannedURL(_ item: ReviewItem) {
        guard let url = selectedPlannedURLs(for: item).first ?? item.plannedURLs.first ?? item.duplicateCopies.first?.url else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func preview(_ item: ReviewItem) {
        let urls = selectedPlannedURLs(for: item) + item.plannedURLs + item.duplicateCopies.map(\.url)
        QuickLookPreviewController.shared.preview(Self.uniqueExistingURLs(urls))
    }

    func revealInFinder(_ copy: DuplicateCopyReview) {
        NSWorkspace.shared.activateFileViewerSelecting([copy.url])
    }

    func revealInFinder(forURL url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func open(_ copy: DuplicateCopyReview) {
        NSWorkspace.shared.open(copy.url)
    }

    func preview(_ copy: DuplicateCopyReview) {
        QuickLookPreviewController.shared.preview([copy.url])
    }

    func validateCleanupPlan() -> TrashPlan? {
        do {
            let plan = try buildCleanupPlan()
            cleanupErrorMessage = nil
            return plan
        } catch {
            cleanupErrorMessage = CleanupPlanRequest.describe(error)
            return nil
        }
    }

    func executeCleanup() {
        guard let plan = validateCleanupPlan() else {
            return
        }

        execute(plan: plan)
    }

    func retryFailedCleanup() {
        // An item that came back is left out: it would only come back again.
        let failedItems = cleanupReportItems.filter { $0.status == .failed }
        guard !failedItems.isEmpty else {
            return
        }

        let plan = TrashPlan(items: failedItems.map { item in
            TrashPlanItem(
                sourceURL: item.sourceURL,
                bytes: item.bytes,
                category: item.category ?? .largeFile,
                reason: item.reason,
                owningAppURL: item.owningAppURL
            )
        })
        execute(plan: plan, preservingReport: true)
    }

    func openTrash() {
        let trashURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true)
        NSWorkspace.shared.open(trashURL)
    }

    private func execute(plan: TrashPlan, preservingReport: Bool = false) {
        // A retry replaces the earlier rows of the files it tries again.
        let plannedPaths = Set(plan.items.map { $0.sourceURL.standardizedFileURL.path })
        let existingReportItems = preservingReport
            ? cleanupReportItems.filter { !plannedPaths.contains($0.sourceURL.standardizedFileURL.path) }
            : []
        let mode = deletionMode
        isCleaning = true
        cleanupResultMessage = nil
        if !preservingReport {
            cleanupReportItems = []
        }

        Task { [weak self] in
            guard let self else { return }
            let trashExecutor = self.trashExecutor
            let scopedAccess = SecurityScopedFolderAccess(urls: self.approvedCleanupRoots())
            let result = await Task.detached(priority: .userInitiated) {
                _ = scopedAccess
                return await trashExecutor.execute(plan, deletionMode: mode)
            }.value

            let trashedSourcePaths = Set(result.trashed.map { $0.sourceURL.standardizedFileURL.path })
            let newReportItems = self.cleanupReportItems(from: result, plan: plan)
            self.cleanupReportItems = existingReportItems + newReportItems
            self.items = self.items.compactMap { self.itemAfterCleanup($0, trashedSourcePaths: trashedSourcePaths) }
            let inTrash = result.trashed.filter { !$0.isPermanentlyDeleted }
            if !mode.isPermanent {
                self.lastCleanupTrashPaths = Set(newReportItems.compactMap { $0.destinationURL?.standardizedFileURL.path })
            }
            self.isCleaning = false
            let deletedCount = result.trashed.count - inTrash.count
            var parts: [String] = []
            if deletedCount > 0 { parts.append("\(deletedCount) permanently deleted") }
            if !inTrash.isEmpty { parts.append("\(inTrash.count) moved to Trash") }
            if parts.isEmpty { parts.append("Nothing removed") }
            parts.append("\(result.skipped.count) skipped")
            let summary = parts.joined(separator: ", ") + "."
            self.cleanupErrorMessage = Self.notRemovedMessage(for: newReportItems)
            // With failures and nothing removed, the error alone says it.
            let onlyFailures = result.trashed.isEmpty && !result.failed.isEmpty
            self.cleanupResultMessage = onlyFailures ? nil : preservingReport ? "Retry complete: \(summary)" : summary
            self.statusMessage = preservingReport ? "Cleanup retry complete" : "Cleanup complete"
            self.manualReviewConfirmed = false
            self.recordCleanupHistory(from: newReportItems)
            self.selectedSection = .cleanupPlan
        }
    }

    private static func notRemovedMessage(for report: [CleanupReportItem]) -> String? {
        let cameBack = report.count { $0.status == .cameBack }
        let failed = report.count { $0.status == .failed }
        var sentences: [String] = []
        if failed > 0 { sentences.append("\(counted(failed, "item")) could not be removed.") }
        if cameBack > 0 { sentences.append("\(counted(cameBack, "item")) came back right after removal.") }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ") + " The report has the details."
    }

    func clearCleanupHistory() {
        cleanupHistoryStore.clear()
        cleanupHistory = []
    }

    func recordCleanupHistoryEntry(_ entry: CleanupHistoryEntry) {
        cleanupHistory = cleanupHistoryStore.record(entry)
    }

    private func recordCleanupHistory(from reportItems: [CleanupReportItem]) {
        let moved = reportItems.filter { $0.status == .moved || $0.status == .deleted }
        guard !moved.isEmpty else {
            return
        }

        var bytesByCategory: [String: Int64] = [:]
        for item in moved {
            let key = (item.category ?? .largeFile).rawValue
            bytesByCategory[key, default: 0] += item.bytes
        }

        let entry = CleanupHistoryEntry(
            bytesFreed: moved.reduce(Int64(0)) { $0 + $1.bytes },
            movedCount: moved.count,
            skippedCount: reportItems.count { $0.status == .skipped },
            failedCount: reportItems.count { $0.status.isStillThere },
            bytesByCategory: bytesByCategory
        )
        cleanupHistory = cleanupHistoryStore.record(entry)
    }

    private func buildCleanupPlan() throws -> TrashPlan {
        let planItems = selectedItems.flatMap { item in
            let plannedURLs = selectedPlannedURLs(for: item)
            return plannedURLs.map { url in
                TrashPlanItem(
                    sourceURL: url,
                    bytes: bytes(for: url, in: item),
                    category: item.category,
                    reason: item.reason,
                    owningAppURL: item.category == .unusedApp && !item.plannedURLs.contains(url) ? item.plannedURLs.first : nil
                )
            }
        }

        return try trashPlanBuilder.buildPlan(
            items: planItems,
            approvedRoots: approvedCleanupRoots()
        )
    }

    private func approvedCleanupRoots() -> [URL] {
        CleanupPlanRequest.uniqueRoots(approvedCleanupRootCandidates())
    }

    private func approvedCleanupRootCandidates() -> [URL] {
        // Cache candidates live in well-known locations outside the user-selected
        // scan roots (e.g. ~/Library/Caches), so approve their parent directories
        // to satisfy the trash plan's containment check.
        let cacheRoots = items
            .filter { $0.category == .cache }
            .flatMap { $0.plannedURLs }
            .map { $0.deletingLastPathComponent() }

        // Related app data lives in standard Library locations outside the scan
        // roots; approve their parents so the containment check passes.
        let relatedDataRoots = items
            .filter { $0.category == .unusedApp }
            .flatMap { $0.relatedData }
            .map { $0.url.deletingLastPathComponent() }

        return Array(Set(scanRoots + appRoots + cacheRoots + relatedDataRoots)).sorted { $0.path < $1.path }
    }

    private func isItemSelected(_ item: ReviewItem) -> Bool {
        if item.duplicateCopies.isEmpty {
            return item.isSelected
        }
        return item.duplicateCopies.contains { $0.isSelected && !$0.isRecommendedKeep }
    }

    private func applyVisibleSelection(
        _ visibleItems: [ReviewItem],
        shouldSelect: (ReviewItem) -> Bool,
        messagePrefix: String,
        isDeselecting: Bool = false
    ) {
        let visibleIDs = Set(visibleItems.map(\.id))
        guard !visibleIDs.isEmpty else {
            return
        }

        previousSelectionSnapshot = items.map(SelectionSnapshot.init(item:))
        var changedCount = 0

        for index in items.indices where visibleIDs.contains(items[index].id) {
            let newSelection = shouldSelect(items[index])
            let oldSelection = isItemSelected(items[index])

            if !items[index].duplicateCopies.isEmpty {
                for copyIndex in items[index].duplicateCopies.indices {
                    items[index].duplicateCopies[copyIndex].isSelected = newSelection && !items[index].duplicateCopies[copyIndex].isRecommendedKeep
                }
                items[index].isSelected = items[index].duplicateCopies.contains { $0.isSelected && !$0.isRecommendedKeep }
            } else {
                items[index].isSelected = newSelection
            }

            if oldSelection != isItemSelected(items[index]) {
                changedCount += 1
            }
        }

        cleanupErrorMessage = nil
        cleanupResultMessage = nil
        cleanupReportItems = []
        manualReviewConfirmed = false
        bulkSelectionUndoMessage = isDeselecting ? "\(counted(changedCount, "visible item")) deselected" : "\(messagePrefix) items selected: \(changedCount)"
    }

    private func matchesReviewScope(_ item: ReviewItem) -> Bool {
        switch reviewFilterScope {
        case .all:
            return true
        case .selected:
            return isItemSelected(item)
        case .unselected:
            return !isItemSelected(item)
        case .highConfidence:
            return item.confidence == .high
        case .needsReview:
            return item.confidence != .high
        case .includesRelatedData:
            return !item.relatedData.isEmpty
        case .failedLastCleanup:
            return failedCleanupSourcePaths.contains { path in
                allCandidateURLs(for: item).contains { $0.standardizedFileURL.path == path }
            }
        }
    }

    private func matchesReviewSearch(_ item: ReviewItem) -> Bool {
        let query = reviewSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return true
        }

        let searchableValues = [
            item.title,
            item.detail,
            item.location,
            item.reason,
            item.category.displayTitle,
            item.confidence.rawValue
        ] + allCandidateURLs(for: item).map(\.path) + item.relatedData.flatMap { [$0.kind, $0.url.lastPathComponent, $0.url.path] }

        return searchableValues.contains { value in
            value.localizedCaseInsensitiveContains(query)
        }
    }

    private var failedCleanupSourcePaths: Set<String> {
        Set(cleanupReportItems.filter { $0.status.isStillThere }.map { $0.sourceURL.standardizedFileURL.path })
    }

    private func allCandidateURLs(for item: ReviewItem) -> [URL] {
        item.plannedURLs + item.duplicateCopies.map(\.url) + item.relatedData.map(\.url)
    }

    private func selectedPlannedURLs(for item: ReviewItem) -> [URL] {
        if item.duplicateCopies.isEmpty {
            guard item.isSelected else {
                return []
            }
            return item.plannedURLs + includedRelatedURLs(for: item)
        }
        return item.duplicateCopies
            .filter { $0.isSelected && !$0.isRecommendedKeep }
            .map(\.url)
    }

    private func selectedBytesForItem(_ item: ReviewItem) -> Int64 {
        if item.duplicateCopies.isEmpty {
            return item.isSelected ? item.bytes + includedRelatedBytes(for: item) : 0
        }
        return item.duplicateCopies
            .filter { $0.isSelected && !$0.isRecommendedKeep }
            .reduce(Int64(0)) { $0 + $1.bytes }
    }

    private func reclaimableBytes(for item: ReviewItem) -> Int64 {
        if item.duplicateCopies.isEmpty {
            return item.bytes + includedRelatedBytes(for: item)
        }
        return item.duplicateCopies
            .filter { !$0.isRecommendedKeep }
            .reduce(Int64(0)) { $0 + $1.bytes }
    }

    private func bulkSelectionPreview(for mode: BulkSelectionMode) -> BulkSelectionPreview {
        let selectedCandidates = items.filter { shouldSelectItem($0, for: mode) }
        let breakdown = Self.cleanupCategoryOrder.compactMap { category -> BulkSelectionPreview.CategoryBreakdown? in
            let categoryItems = selectedCandidates.filter { $0.category == category }
            guard !categoryItems.isEmpty else { return nil }
            return BulkSelectionPreview.CategoryBreakdown(
                category: category,
                itemCount: categoryItems.count,
                filesystemEntryCount: categoryItems.reduce(0) { $0 + bulkFilesystemEntryCount(for: $1) },
                bytes: categoryItems.reduce(Int64(0)) { $0 + bulkBytes(for: $1) }
            )
        }

        let excludedCaches = mode == .suggestedWithoutCaches ? items.filter { $0.category == .cache && $0.confidence == .high } : []

        return BulkSelectionPreview(
            mode: mode,
            itemCount: selectedCandidates.count,
            filesystemEntryCount: selectedCandidates.reduce(0) { $0 + bulkFilesystemEntryCount(for: $1) },
            bytes: selectedCandidates.reduce(Int64(0)) { $0 + bulkBytes(for: $1) },
            categoryBreakdown: breakdown,
            excludedCacheItemCount: excludedCaches.count,
            excludedCacheBytes: excludedCaches.reduce(Int64(0)) { $0 + bulkBytes(for: $1) }
        )
    }

    private func shouldSelectItem(_ item: ReviewItem, for mode: BulkSelectionMode) -> Bool {
        guard item.confidence == .high else {
            return false
        }

        switch mode {
        case .suggestedWithoutCaches:
            return item.category != .cache
        case .reviewedCaches:
            return item.category == .cache
        }
    }

    private func bulkFilesystemEntryCount(for item: ReviewItem) -> Int {
        if item.duplicateCopies.isEmpty {
            return max(1, item.plannedURLs.count)
        }
        return item.duplicateCopies.count { !$0.isRecommendedKeep }
    }

    private func bulkBytes(for item: ReviewItem) -> Int64 {
        if item.duplicateCopies.isEmpty {
            return item.bytes
        }
        return item.duplicateCopies
            .filter { !$0.isRecommendedKeep }
            .reduce(Int64(0)) { $0 + $1.bytes }
    }

    private static let cleanupCategoryOrder: [CleanupCategory] = [.duplicate, .largeFile, .unusedApp, .cache]

    /// Related app-data entries that should join the cleanup plan, gated by the
    /// opt-in "deep uninstall" toggle and applicable only to unused apps.
    private func includedRelatedURLs(for item: ReviewItem) -> [URL] {
        guard includeRelatedAppData, item.category == .unusedApp else {
            return []
        }
        return item.relatedData.map(\.url)
    }

    private func includedRelatedBytes(for item: ReviewItem) -> Int64 {
        guard includeRelatedAppData, item.category == .unusedApp else {
            return 0
        }
        return item.relatedData.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    private func bytes(for url: URL, in item: ReviewItem) -> Int64 {
        if let copy = item.duplicateCopies.first(where: { $0.url == url }) {
            return copy.bytes
        }
        if let related = item.relatedData.first(where: { $0.url == url }) {
            return related.sizeBytes
        }
        // The item's own size applies to its primary planned entry (e.g. an app
        // bundle, a large file). A single-entry item always uses it directly.
        if item.plannedURLs.contains(url) || (item.plannedURLs.count <= 1 && item.relatedData.isEmpty) {
            return item.bytes
        }
        // Anything else: measure the entry rather than splitting a total evenly.
        if let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey]),
           let measured = values.totalFileAllocatedSize ?? values.fileSize {
            return Int64(measured)
        }
        return 0
    }

    private func itemAfterCleanup(_ item: ReviewItem, trashedSourcePaths: Set<String>) -> ReviewItem? {
        if item.duplicateCopies.isEmpty {
            let plannedURLs = selectedPlannedURLs(for: item)
            return plannedURLs.contains { trashedSourcePaths.contains($0.standardizedFileURL.path) } ? nil : item
        }

        var updatedItem = item
        updatedItem.duplicateCopies.removeAll { copy in
            trashedSourcePaths.contains(copy.url.standardizedFileURL.path)
        }
        for copyIndex in updatedItem.duplicateCopies.indices {
            updatedItem.duplicateCopies[copyIndex].isSelected = false
        }
        updatedItem.isSelected = false

        let removableCopies = updatedItem.duplicateCopies.filter { !$0.isRecommendedKeep }
        return removableCopies.isEmpty ? nil : updatedItem
    }

    func chooseFolders() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.prompt = "Use Folders"
        panel.message = "Choose folders to scan for duplicates and large files."

        guard panel.runModal() == .OK else {
            return
        }

        let merged = scanRoots + panel.urls
        scanRoots = Array(Dictionary(grouping: merged, by: { $0.standardizedFileURL.path }).compactMap { $0.value.first })
        folderBookmarkStore.saveScanRoots(scanRoots)
        statusMessage = "\(counted(scanRoots.count, "folder")) selected"
    }

    func chooseAppFolders() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.prompt = "Use App Folders"
        panel.message = "Choose folders that contain .app bundles."

        guard panel.runModal() == .OK else {
            return
        }

        let merged = appRoots + panel.urls
        appRoots = Array(Dictionary(grouping: merged, by: { $0.standardizedFileURL.path }).compactMap { $0.value.first })
        folderBookmarkStore.saveAppRoots(appRoots)
        statusMessage = "\(appRoots.count) app folders selected"
    }

    func startOrCancelScan() {
        if isScanning {
            scanTask?.cancel()
            scanTask = nil
            scanGeneration += 1
            isScanning = false
            progress = 0
            scanPhase = "Cancelled"
            currentScanLocation = nil
            statusMessage = "Scan cancelled"
            return
        }

        startScan()
    }

    private func startScan() {
        let roots = scanRoots
        let appRoots = appRoots
        let options = ScanOptions(
            includeHiddenFiles: includeHiddenFiles,
            includeSystemFolders: includeSystemFolders,
            includeCaches: includeCaches,
            minimumDuplicateSize: minimumDuplicateSize,
            largeFileThreshold: largeFileThreshold
        )

        items = []
        folderUsage = []
        cleanupErrorMessage = nil
        cleanupResultMessage = nil
        cleanupReportItems = []
        scannedFiles = 0
        scannedBytes = 0
        skippedItems = 0
        permissionErrors = 0
        scanIssues = []
        progress = 0
        scanPhase = "Preparing"
        currentScanLocation = nil
        currentRootIndex = 0
        rootCount = roots.count
        isScanning = true
        scanDidFail = false
        statusMessage = "Scanning approved folders"

        scanGeneration += 1
        let generation = scanGeneration
        scanTask = Task { [weak self] in
            guard let self else { return }

            do {
                // Run file enumeration off the MainActor so indexing tens of thousands of files
                // never stalls the UI with per-file actor hops.
                let indexing = Task.detached(priority: .userInitiated) {
                    let scanner = FileInventoryScanner()
                    let scopedAccess = SecurityScopedFolderAccess(urls: roots + appRoots)
                    defer { _ = scopedAccess }

                    var records: [FileRecord] = []
                    var summary = ScanSummary(scannedFiles: 0, scannedBytes: 0, skippedItems: 0, permissionErrors: 0)
                    var issues: [ScanIssue] = []
                    var lastProgressUpdate = Date.distantPast

                    for try await event in scanner.scan(request: ScanRequest(roots: roots, options: options)) {
                        try Task.checkCancellation()

                        switch event {
                        case .started:
                            await MainActor.run { [weak self] in
                                guard let self, self.scanGeneration == generation else { return }
                                self.scanPhase = "Indexing files"
                                self.statusMessage = "Indexing files"
                            }
                        case .rootStarted(let url, let index, let total):
                            await MainActor.run { [weak self] in
                                guard let self, self.scanGeneration == generation else { return }
                                self.scanPhase = "Indexing files"
                                self.currentScanLocation = url.path(percentEncoded: false)
                                self.currentRootIndex = index
                                self.rootCount = total
                                self.progress = 0
                            }
                        case .indexedFile(let record):
                            records.append(record)
                        case .skipped(let url, let reason):
                            if issues.count < 100 {
                                issues.append(ScanIssue(kind: .skipped, url: url, message: reason))
                            }
                        case .permissionDenied(let url, let error):
                            if issues.count < 100 {
                                issues.append(ScanIssue(kind: .permissionDenied, url: url, message: error.localizedDescription))
                            }
                        case .progress(let progress):
                            let now = Date()
                            if now.timeIntervalSince(lastProgressUpdate) >= 0.15 {
                                lastProgressUpdate = now
                                await MainActor.run { [weak self] in
                                    guard let self, self.scanGeneration == generation else { return }
                                    self.applyScanProgress(progress)
                                }
                            }
                        case .completed(let completedSummary):
                            summary = completedSummary
                        }
                    }

                    return (records: records, summary: summary, issues: issues)
                }
                // Detached work does not inherit cancellation, so pass it on.
                let scanOutput = try await withTaskCancellationHandler {
                    try await indexing.value
                } onCancel: {
                    indexing.cancel()
                }

                try Task.checkCancellation()

                self.scannedFiles = scanOutput.summary.scannedFiles
                self.scannedBytes = scanOutput.summary.scannedBytes
                self.skippedItems = scanOutput.summary.skippedItems
                self.permissionErrors = scanOutput.summary.permissionErrors
                self.scanIssues = scanOutput.issues
                self.scanPhase = "Analyzing results"
                self.currentScanLocation = nil
                self.progress = 0.9
                self.statusMessage = "Analyzing files"
                self.refreshPermissionReadiness()

                let records = scanOutput.records
                let analysis = Task.detached(priority: .userInitiated) {
                    try await CleanupAnalysis().analyze(files: records, options: options, appRoots: appRoots, scanRoots: roots)
                }
                let result = try await withTaskCancellationHandler {
                    try await analysis.value
                } onCancel: {
                    analysis.cancel()
                }
                try Task.checkCancellation()

                self.items = Self.reviewItems(from: result)
                self.preselectSafeItems()
                self.folderUsage = result.folderUsage
                self.progress = 1
                self.scanPhase = "Complete"
                self.currentScanLocation = nil
                self.isScanning = false
                self.hasCompletedScan = true
                self.scanDidFail = false
                self.statusMessage = "Scan complete"
                self.applyVisualQASectionIfNeeded()
            } catch is CancellationError {
                guard self.scanGeneration == generation else { return }
                self.progress = 0
                self.scanPhase = "Cancelled"
                self.currentScanLocation = nil
                self.isScanning = false
                self.statusMessage = "Scan cancelled"
            } catch {
                guard self.scanGeneration == generation else { return }
                self.progress = 0
                self.scanPhase = "Failed"
                self.currentScanLocation = nil
                self.isScanning = false
                self.scanDidFail = true
                self.statusMessage = "Scan failed: \(error.localizedDescription)"
                self.refreshPermissionReadiness()
            }
        }
    }

    private func applyScanProgress(_ snapshot: ScanProgress) {
        scannedFiles = snapshot.scannedFiles
        scannedBytes = snapshot.scannedBytes
        skippedItems = snapshot.skippedItems
        permissionErrors = snapshot.permissionErrors
        currentRootIndex = snapshot.rootIndex
        rootCount = snapshot.rootCount
        currentScanLocation = snapshot.currentRoot?.path(percentEncoded: false)
        // Stay indeterminate while indexing; the determinate tail begins at the
        // analysis phase (.completed sets 0.9, the final result sets 1).
        progress = 0
    }

    private func cleanupPlanWarnings(for selectedItems: [ReviewItem]) -> [String] {
        var warnings: [String] = []

        if selectedItems.contains(where: { !$0.duplicateCopies.isEmpty }) {
            warnings.append("Duplicate groups keep at least one copy; recommended keep copies are not selected.")
        }

        if selectedItems.contains(where: { $0.category == .unusedApp }) {
            if includeRelatedAppData {
                warnings.append("Deep uninstall is on: related app data matched by bundle identifier will also be removed.")
            } else {
                warnings.append("Unused app cleanup moves only the app bundle; related app data is excluded.")
            }
        }

        if selectedItems.contains(where: { $0.category == .cache }) {
            warnings.append("Caches are regenerable, but review cache-heavy selections before removing them.")
        }

        return warnings
    }

    func refreshPermissionReadiness(probeFullDiskAccess: Bool = false) {
        if probeFullDiskAccess {
            fullDiskAccessSnapshot = FullDiskAccess.probe()
        }
        isFullDiskAccessGranted = fullDiskAccessSnapshot.hasFullAccess
        var items: [PermissionReadinessItem] = []
        var rootIssues = rootReadinessIssues(for: scanRoots, label: "File root")
        rootIssues += rootReadinessIssues(for: appRoots, label: "App root")

        if scanRoots.isEmpty {
            rootIssues.append(PermissionReadinessItem(
                title: "No file folders selected",
                detail: "Choose at least one folder before scanning for duplicates and large files.",
                severity: .warning,
                url: nil
            ))
        }

        if rootIssues.isEmpty {
            items.append(PermissionReadinessItem(
                title: "Selected folders accessible",
                detail: "\(scanRoots.count) file roots and \(appRoots.count) app roots are ready to scan.",
                severity: .ready,
                url: nil
            ))
        } else {
            items.append(contentsOf: rootIssues.prefix(6))
        }

        switch fullDiskAccessSnapshot.coverage {
        case .full:
            items.append(PermissionReadinessItem(
                title: "Full Disk Access: Granted",
                detail: "LittleTidy can inspect all protected locations it uses without restrictions.",
                severity: .ready,
                url: nil
            ))
        case .partial(let allowedCount, let totalChecked):
            let deniedNames = fullDiskAccessSnapshot.deniedProtectedAreas.map(\.title).joined(separator: ", ")
            items.append(PermissionReadinessItem(
                title: "Full Disk Access: Partial (\(allowedCount) of \(totalChecked) folders)",
                detail: deniedNames.isEmpty
                    ? "Some protected folders are accessible while others remain restricted."
                    : "Still restricted: \(deniedNames). On macOS 27.3+, you can grant access only to the folders you want.",
                severity: .advisory,
                url: nil
            ))
        case .none:
            if includeSystemFolders || permissionErrors > 0 {
                items.append(PermissionReadinessItem(
                    title: "Full Disk Access: Required for Protected Areas",
                    detail: "Protected locations such as Trash, backups, and Mail downloads require Full Disk Access (or per-folder access on macOS 27.3+).",
                    severity: .warning,
                    url: nil
                ))
            } else {
                items.append(PermissionReadinessItem(
                    title: "Full Disk Access: Not Granted (Optional)",
                    detail: "Folder-based scans work with selected folders. Grant Full Disk Access (or per-folder access on macOS 27.3+) to unlock Trash, backups, and Mail attachments.",
                    severity: .advisory,
                    url: nil
                ))
            }
        }

        permissionReadinessItems = items
    }

    private func rootReadinessIssues(for roots: [URL], label: String) -> [PermissionReadinessItem] {
        roots.compactMap { root in
            if !includeSystemFolders, Self.isSystemRoot(root) {
                return PermissionReadinessItem(
                    title: "\(label) blocked by settings",
                    detail: "\(root.path(percentEncoded: false)) is a system location. Enable system folders only when you intend to scan it.",
                    severity: .warning,
                    url: root
                )
            }

            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) else {
                return PermissionReadinessItem(
                    title: "\(label) missing",
                    detail: root.path(percentEncoded: false),
                    severity: .warning,
                    url: root
                )
            }

            guard isDirectory.boolValue else {
                return PermissionReadinessItem(
                    title: "\(label) is not a folder",
                    detail: root.path(percentEncoded: false),
                    severity: .warning,
                    url: root
                )
            }

            guard FileManager.default.isReadableFile(atPath: root.path) else {
                return PermissionReadinessItem(
                    title: "\(label) not readable",
                    detail: "\(root.path(percentEncoded: false)) may need folder permission or Full Disk Access.",
                    severity: .warning,
                    url: root
                )
            }

            return nil
        }
    }

    private func recordScanIssue(kind: ScanIssue.Kind, url: URL, message: String) {
        guard scanIssues.count < 100 else {
            return
        }
        scanIssues.append(ScanIssue(kind: kind, url: url, message: message))
    }

    private func applyVisualQASectionIfNeeded() {
        guard let value = ProcessInfo.processInfo.environment["LITTLE_TIDY_VISUAL_SECTION"] else {
            return
        }

        switch value {
        case "duplicates":
            selectedSection = .duplicates
        case "large-files":
            selectedSection = .largeFiles
        case "unused-apps":
            selectedSection = .unusedApps
        case "caches":
            selectedSection = .caches
        case "cleanup-plan":
            selectedSection = .cleanupPlan
        default:
            break
        }
    }

    private static func qaFixtureRoot() -> URL {
        if let override = ProcessInfo.processInfo.environment["LITTLE_TIDY_FIXTURE_ROOT"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }

        let workingDirectoryCandidate = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appendingPathComponent("QA/LittleTidyFixture", isDirectory: true)
        if FileManager.default.fileExists(atPath: workingDirectoryCandidate.path) {
            return workingDirectoryCandidate
        }

        let sourceRootCandidate = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("QA/LittleTidyFixture", isDirectory: true)
        if FileManager.default.fileExists(atPath: sourceRootCandidate.path) {
            return sourceRootCandidate
        }

        return workingDirectoryCandidate
    }

    private struct SelectionSnapshot {
        let itemID: ReviewItem.ID
        let isSelected: Bool
        let duplicateCopySelections: [DuplicateCopyReview.ID: Bool]

        init(item: ReviewItem) {
            itemID = item.id
            isSelected = item.isSelected
            duplicateCopySelections = Dictionary(uniqueKeysWithValues: item.duplicateCopies.map { ($0.id, $0.isSelected) })
        }
    }

    private func persistApprovedFolders() {
        folderBookmarkStore.saveScanRoots(scanRoots)
        folderBookmarkStore.saveAppRoots(appRoots)
    }

    /// The Settings window writes preferences directly to UserDefaults. Without
    /// reloading them, the store would keep acting on stale values (for example
    /// trashing while Settings says permanent delete) and its next save would
    /// overwrite the user's change.
    private func observeExternalPreferenceChanges() {
        preferencesSubscription = NotificationCenter.default
            .publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.applyExternalPreferences()
                }
            }
    }

    /// Assigns only values that differ, so the didSet saves this triggers write
    /// back identical values and the next notification changes nothing.
    func applyExternalPreferences() {
        let preferences = scanPreferencesStore.load()
        if includeHiddenFiles != preferences.includeHiddenFiles { includeHiddenFiles = preferences.includeHiddenFiles }
        if includeSystemFolders != preferences.includeSystemFolders { includeSystemFolders = preferences.includeSystemFolders }
        if includeCaches != preferences.includeCaches { includeCaches = preferences.includeCaches }
        if includeRelatedAppData != preferences.includeRelatedAppData { includeRelatedAppData = preferences.includeRelatedAppData }
        if enableTrashWatcher != preferences.enableTrashWatcher { enableTrashWatcher = preferences.enableTrashWatcher }
        if minimumDuplicateSize != preferences.minimumDuplicateSize { minimumDuplicateSize = preferences.minimumDuplicateSize }
        if largeFileThreshold != preferences.largeFileThreshold { largeFileThreshold = preferences.largeFileThreshold }
        if allowPermanentDeletion != preferences.allowPermanentDeletion { allowPermanentDeletion = preferences.allowPermanentDeletion }
        if deletionMode != preferences.deletionMode { deletionMode = preferences.deletionMode }
    }

    private func persistScanPreferences() {
        scanPreferencesStore.save(ScanPreferences(
            includeHiddenFiles: includeHiddenFiles,
            includeSystemFolders: includeSystemFolders,
            includeCaches: includeCaches,
            includeRelatedAppData: includeRelatedAppData,
            enableTrashWatcher: enableTrashWatcher,
            minimumDuplicateSize: minimumDuplicateSize,
            largeFileThreshold: largeFileThreshold,
            allowPermanentDeletion: allowPermanentDeletion,
            deletionMode: deletionMode
        ))
    }

    func sortedItems(_ items: [ReviewItem]) -> [ReviewItem] {
        items.sorted { lhs, rhs in
            switch reviewSortOption {
            case .largestFirst:
                if lhs.bytes != rhs.bytes {
                    return lhs.bytes > rhs.bytes
                }
            case .smallestFirst:
                if lhs.bytes != rhs.bytes {
                    return lhs.bytes < rhs.bytes
                }
            case .name:
                let comparison = lhs.title.localizedStandardCompare(rhs.title)
                if comparison != .orderedSame {
                    return comparison == .orderedAscending
                }
            case .confidence:
                let lhsRank = confidenceRank(lhs.confidence)
                let rhsRank = confidenceRank(rhs.confidence)
                if lhsRank != rhsRank {
                    return lhsRank < rhsRank
                }
            case .location:
                let comparison = lhs.location.localizedStandardCompare(rhs.location)
                if comparison != .orderedSame {
                    return comparison == .orderedAscending
                }
            }

            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    private func confidenceRank(_ confidence: Confidence) -> Int {
        switch confidence {
        case .high:
            return 0
        case .medium:
            return 1
        case .low:
            return 2
        }
    }

    private func cleanupReportItems(from result: TrashExecutionResult, plan: TrashPlan) -> [CleanupReportItem] {
        var planItemsByPath: [String: TrashPlanItem] = [:]
        for item in plan.items {
            planItemsByPath[item.sourceURL.standardizedFileURL.path] = item
        }

        let movedItems = result.trashed.map { trashed in
            let planItem = planItemsByPath[trashed.sourceURL.standardizedFileURL.path]
            return CleanupReportItem(
                sourceURL: trashed.sourceURL,
                destinationURL: trashed.isPermanentlyDeleted ? nil : trashed.trashURL,
                status: trashed.isPermanentlyDeleted ? .deleted : .moved,
                message: trashed.isPermanentlyDeleted ? "Permanently deleted" : "Moved to Trash",
                reason: planItem?.reason ?? "Cleanup plan item",
                category: planItem?.category,
                bytes: planItem?.bytes ?? 0
            )
        }

        let skippedItems = result.skipped.map { url in
            let planItem = planItemsByPath[url.standardizedFileURL.path]
            return CleanupReportItem(
                sourceURL: url,
                destinationURL: nil,
                status: .skipped,
                message: "Source file was already missing",
                reason: planItem?.reason ?? "Cleanup plan item",
                category: planItem?.category,
                bytes: planItem?.bytes ?? 0
            )
        }

        let failedItems = result.failed.map { failed in
            let planItem = planItemsByPath[failed.url.standardizedFileURL.path]
            let comeback = failed.error as? FileRemover.Comeback
            return CleanupReportItem(
                sourceURL: failed.url,
                destinationURL: comeback?.trashURL,
                status: comeback == nil ? .failed : .cameBack,
                message: failed.error.localizedDescription,
                reason: planItem?.reason ?? "Cleanup plan item",
                category: planItem?.category,
                bytes: planItem?.bytes ?? 0,
                owningAppURL: planItem?.owningAppURL
            )
        }

        return movedItems + skippedItems + failedItems
    }

    var isLoadingApplications = false

    /// Quickly scans installed non-system applications so the Applications section
    /// works immediately without waiting for a full multi-folder file index.
    func refreshApplicationsIfNeeded(force: Bool = false) {
        Task { [weak self] in
            await self?.refreshApplicationsIfNeededAsync(force: force)
        }
    }

    func refreshApplicationsIfNeededAsync(force: Bool = false) async {
        guard !isScanning, !isLoadingApplications else { return }
        if !force && !items(for: .unusedApp).isEmpty { return }
        let roots = appRoots
        isLoadingApplications = true
        defer { isLoadingApplications = false }
        let classified = await Task.detached(priority: .userInitiated) {
            let analyzer = AppUsageAnalyzer()
            return analyzer.classify(analyzer.scanApplications(in: roots))
        }.value
        guard !Task.isCancelled else { return }
        let appReviewItems = classified.map(Self.appReviewItem(for:))
        items.removeAll { $0.category == .unusedApp }
        items.append(contentsOf: appReviewItems)
    }

    subscript(startsAtLogin id: String) -> Bool {
        get { startupItems.first(where: { $0.id == id })?.isDisabled != true }
        set {
            guard let item = startupItems.first(where: { $0.id == id }) else { return }
            setStartsAtLogin(newValue, item: item)
        }
    }

    subscript(everydaySelected id: String) -> Bool {
        get { everydaySelection.contains(id) }
        set {
            let isSelected = everydaySelection.contains(id)
            guard newValue != isSelected else { return }
            guard let item = everydayResults.values.lazy.flatMap(\.items).first(where: { $0.id == id }) else { return }
            toggleEverydaySelection(item)
        }
    }

    subscript(developerStorageSelected id: String) -> Bool {
        get { selectedDeveloperStorageItemIDs.contains(id) }
        set {
            guard let item = developerStorageInventory.items.first(where: { $0.id == id }) else { return }
            setDeveloperStorageItemSelection(item, isSelected: newValue)
        }
    }

    subscript(reviewItemSelected id: ReviewItem.ID) -> Bool {
        get { items.first(where: { $0.id == id })?.isSelected ?? false }
        set {
            guard let item = items.first(where: { $0.id == id }) else { return }
            setSelection(for: item, isSelected: newValue)
        }
    }

    subscript(duplicateCopySelected itemID: ReviewItem.ID, copyID copyID: DuplicateCopyReview.ID) -> Bool {
        get {
            items.first(where: { $0.id == itemID })?
                .duplicateCopies.first(where: { $0.id == copyID })?
                .isSelected ?? false
        }
        set {
            guard let item = items.first(where: { $0.id == itemID }),
                  let copy = item.duplicateCopies.first(where: { $0.id == copyID }) else { return }
            setDuplicateCopySelection(item: item, copy: copy, isSelected: newValue)
        }
    }

    private static func appReviewItem(for classified: ClassifiedAppUsage) -> ReviewItem {
        ReviewItem(
            category: .unusedApp,
            title: classified.record.displayName,
            detail: appDetail(for: classified),
            location: classified.record.appURL.deletingLastPathComponent().path(percentEncoded: false),
            bytes: classified.record.appSizeBytes,
            confidence: classified.record.confidence,
            reason: classified.reason,
            plannedURLs: [classified.record.appURL],
            contentHash: nil,
            bundleIdentifier: classified.record.bundleIdentifier,
            lastOpenedDate: classified.record.lastOpenedDate,
            installDate: classified.record.installDate,
            duplicateCopies: [],
            relatedData: classified.record.relatedData,
            isSelected: false
        )
    }

    private static func reviewItems(from result: CleanupAnalysisResult) -> [ReviewItem] {
        let duplicateItems = result.duplicateGroups.map { group in
            let removableFiles = group.files.filter { $0.id != group.recommendedKeep?.id }
            let duplicateCopies = group.files.map { file in
                DuplicateCopyReview(
                    url: file.url,
                    bytes: file.storageSize,
                    isRecommendedKeep: file.id == group.recommendedKeep?.id,
                    isSelected: false
                )
            }
            return ReviewItem(
                category: .duplicate,
                title: group.files.first?.url.lastPathComponent ?? "Duplicate group",
                detail: "\(group.files.count) matching copies",
                location: group.recommendedKeep?.url.deletingLastPathComponent().path(percentEncoded: false) ?? "Unknown location",
                bytes: group.reclaimableBytes,
                confidence: group.confidence,
                reason: "Same size and SHA-256 hash. Keeps: \(group.recommendedKeep?.url.lastPathComponent ?? "one copy").",
                plannedURLs: removableFiles.map(\.url),
                contentHash: group.contentHash,
                bundleIdentifier: nil,
                lastOpenedDate: nil,
                installDate: nil,
                duplicateCopies: duplicateCopies,
                isSelected: false
            )
        }

        let largeFileItems = result.largeFiles.map { candidate in
            ReviewItem(
                category: .largeFile,
                title: candidate.file.url.lastPathComponent,
                detail: dateDetail(for: candidate.file),
                location: candidate.file.url.deletingLastPathComponent().path(percentEncoded: false),
                bytes: candidate.file.storageSize,
                confidence: candidate.confidence,
                reason: candidate.reason,
                plannedURLs: [candidate.file.url],
                contentHash: nil,
                bundleIdentifier: nil,
                lastOpenedDate: nil,
                installDate: nil,
                duplicateCopies: [],
                isSelected: false
            )
        }

        let appItems = result.installedApps.map(Self.appReviewItem(for:))

        let cacheItems = result.caches.map { candidate in
            ReviewItem(
                category: .cache,
                title: candidate.displayName,
                detail: cacheDetail(for: candidate),
                location: candidate.url.deletingLastPathComponent().path(percentEncoded: false),
                bytes: candidate.sizeBytes,
                confidence: candidate.confidence,
                reason: candidate.reason,
                plannedURLs: [candidate.url],
                contentHash: nil,
                bundleIdentifier: nil,
                lastOpenedDate: nil,
                installDate: nil,
                duplicateCopies: [],
                isSelected: false
            )
        }

        return duplicateItems + largeFileItems + appItems + cacheItems
    }

    private static func cacheDetail(for candidate: CacheCandidate) -> String {
        guard let lastModified = candidate.lastModified else {
            return "Regenerable cache"
        }
        return "Last updated \(lastModified.formatted(date: .abbreviated, time: .omitted))"
    }

    private static func dateDetail(for file: FileRecord) -> String {
        guard let date = file.lastAccessDate ?? file.modificationDate else {
            return "Date unavailable"
        }
        return "Last touched \(date.formatted(date: .abbreviated, time: .omitted))"
    }

    private static func appDetail(for classified: ClassifiedAppUsage) -> String {
        if let lastOpenedDate = classified.record.lastOpenedDate {
            return "Last opened \(lastOpenedDate.formatted(date: .abbreviated, time: .omitted))"
        }
        return classified.category == .unknownUsage ? "Usage unknown" : classified.category.rawValue
    }

    private static func defaultScanRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let names = ["Downloads", "Desktop", "Documents", "Movies", "Music", "Pictures"]
        return names
            .map { home.appendingPathComponent($0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func defaultApplicationRoots() -> [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]
        .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func isSystemRoot(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let blockedPrefixes = ["/System", "/Library", "/private", "/usr", "/bin", "/sbin"]
        return blockedPrefixes.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    private static func uniqueExistingURLs(_ urls: [URL]) -> [URL] {
        var seenPaths: Set<String> = []
        return urls.filter { url in
            let path = url.standardizedFileURL.path
            guard FileManager.default.fileExists(atPath: path), !seenPaths.contains(path) else {
                return false
            }
            seenPaths.insert(path)
            return true
        }
    }
}
