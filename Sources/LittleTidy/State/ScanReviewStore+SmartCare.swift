import Foundation
import LittleTidyCore

extension ScanReviewStore {
    private static let aiCategories: Set<DeveloperStorageCategory> = [.aiModelsAndAgents, .aiCaches, .aiGeneratedArtifacts]

    /// Builds the Smart Care cards from what the existing analyzers found.
    func smartCareCards(startupItemCount: Int) -> [SmartCareCard] {
        var inputs = SmartCareInputs()

        let developerItems = developerStorageInventory.items
        let leftOutIDs = Set(SmartCareCleanPlanner.plan(from: developerItems, xcodeIsRunning: isXcodeRunning).skipped.map(\.itemID))
        inputs.entries[.developer] = developerItems
            .filter { !Self.aiCategories.contains($0.category) }
            .map { Self.entry(for: $0, leftOut: leftOutIDs.contains($0.id)) }
        inputs.entries[.aiTools] = developerItems
            .filter { Self.aiCategories.contains($0.category) }
            .map { Self.entry(for: $0, leftOut: leftOutIDs.contains($0.id)) }
        if isScanningDeveloperStorage {
            inputs.states[.developer] = .scanning
            inputs.states[.aiTools] = .scanning
        }

        inputs.entries[.caches] = items(for: .cache).map { item in
            SmartCareEntry(
                path: item.plannedURLs.first?.path ?? item.id.uuidString,
                bytes: item.bytes,
                // The app never preselects caches (see `suggestedWithoutCaches`),
                // so they are Review here too: a person decides, not a default.
                tier: .review
            )
        }
        if isScanning { inputs.states[.caches] = .scanning }

        if trashNeedsAccess {
            inputs.states[.trash] = .needsAccess("Allow Full Disk Access to read the Trash.")
        } else if let trashPreview {
            inputs.entries[.trash] = trashPreview.items.map {
                SmartCareEntry(path: $0.url.path, bytes: $0.bytes, tier: .review)
            }
        }

        inputs.entries[.unusedApps] = items(for: .unusedApp)
            .filter { $0.reason != "App was opened recently." }
            .map { item in
                // Removing an app is always a decision, never a default.
                SmartCareEntry(path: item.plannedURLs.first?.path ?? item.id.uuidString, bytes: item.bytes, tier: .review)
            }
        if isScanning { inputs.states[.unusedApps] = .scanning }

        for kind in EverydaySpaceKind.allCases {
            let card = kind.cardID
            if let result = everydayResults[kind] {
                inputs.entries[card] = result.items.map { SmartCareEntry(path: $0.url.path, bytes: $0.bytes, tier: $0.tier) }
                switch result.problem {
                case .needsAccess: inputs.states[card] = .needsAccess("Allow Full Disk Access to read this folder.")
                case .folderNotApproved: inputs.states[card] = .needsFolder("Approve your Downloads folder to look for old installers.")
                case .cannotVerify: inputs.states[card] = .failed("Could not confirm which apps are installed, so nothing is listed.")
                case nil: break
                }
            } else if isScanningEveryday {
                inputs.states[card] = .scanning
            }
        }

        if let date = developerStorageInventory.latestLocalSnapshotAt {
            inputs.headlineText[.snapshots] = date.formatted(date: .abbreviated, time: .omitted)
            inputs.infoText[.snapshots] = "Latest local snapshot."
        }
        let startupCount = startupItems.isEmpty ? startupItemCount : startupItems.count
        if startupCount > 0 {
            let broken = startupItems.count(where: \.isBroken)
            inputs.headlineText[.startupItems] = counted(startupCount, "item")
            inputs.infoText[.startupItems] = broken > 0
                ? "launchd items start with your Mac. \(broken) point\(broken == 1 ? "s" : "") to something that is gone."
                : "launchd items start with your Mac."
            
        }

        return SmartCareBuilder.cards(from: inputs)
    }

    private static func entry(for item: DeveloperStorageItem, leftOut: Bool = false) -> SmartCareEntry {
        SmartCareEntry(
            path: item.url?.path ?? "developer-item:\(item.id)",
            bytes: item.bytes,
            tier: item.recommendation,
            isLeftOut: leftOut
        )
    }

    // MARK: - Actions

    /// Selects the card's recommended items and opens the existing
    /// confirmation (Cleanup Plan or Developer Storage). Nothing is removed here.
    func prepareSmartCareClean(_ card: SmartCareCard) {
        guard card.canClean else { return }
        let recommendedPaths = Set(card.entries.filter { $0.tier == .recommended }.map(\.path))
        switch card.cardID {
        case .caches:
            clearSelection()
            for item in items(for: .cache) where item.confidence == .high {
                if let path = item.plannedURLs.first?.path, recommendedPaths.contains(path) {
                    setSelection(for: item, isSelected: true)
                }
            }
            selectedSection = .cleanupPlan
        case .developer, .aiTools:
            selectedDeveloperStorageItemIDs = []
            for item in developerStorageInventory.items where item.recommendation == .recommended {
                let path = item.url?.path ?? "developer-item:\(item.id)"
                if recommendedPaths.contains(path) {
                    setDeveloperStorageItemSelection(item, isSelected: true)
                }
            }
            selectedSection = .developerStorage
        case .trash, .unusedApps, .leftovers, .snapshots, .startupItems, .mailAttachments, .iosBackups, .installers:
            break
        }
    }

    func reviewSmartCare(_ card: SmartCareCard) {
        switch card.cardID {
        case .developer, .aiTools: selectedSection = .developerStorage
        case .caches: selectedSection = .caches
        case .trash: openTrash()
        case .unusedApps: selectedSection = .unusedApps
        case .snapshots: break // Information only: macOS releases this space itself.
        case .startupItems: showStartupItems = true
        case .mailAttachments: reviewEveryday(.mailDownloads)
        case .iosBackups: reviewEveryday(.iosBackups)
        case .installers: reviewEveryday(.installers)
        case .leftovers: reviewEveryday(.appLeftovers)
        }
    }

    func refreshTrashPreview() {
        Task { [weak self] in
            await self?.refreshTrashPreviewAsync()
        }
    }

    func refreshTrashPreviewAsync() async {
        let emptier = makeTrashEmptier()
        let lastCleanup = lastCleanupTrashPaths
        let outcome: Result<TrashEmptyPreview, Error> = await Task.detached(priority: .utility) {
            Result { try emptier.preview(lastCleanupPaths: lastCleanup) }
        }.value
        guard !Task.isCancelled else { return }
        switch outcome {
        case .success(let preview):
            trashPreview = preview
            trashNeedsAccess = false
        case .failure:
            trashPreview = nil
            trashNeedsAccess = true
        }
    }

    /// Permanent removal of the Trash's contents. Only called after the
    /// Trash card's own confirmation sheet, and only for the items it listed.
    func emptyTrash() {
        guard !isEmptyingTrash, let confirmed = trashPreview else { return }
        isEmptyingTrash = true
        trashEmptyResult = nil
        let emptier = makeTrashEmptier()
        Task { [weak self] in
            let result = await emptier.empty(confirmed: confirmed)
            guard let self else { return }
            self.trashEmptyResult = result
            self.isEmptyingTrash = false
            self.lastCleanupTrashPaths.subtract(result.removed.map { $0.standardizedFileURL.path })
            self.refreshTrashPreview()
        }
    }

    private func makeTrashEmptier() -> TrashEmptier {
        TrashEmptier { await DeveloperToolActivityChecker().openFileSnapshot() }
    }

    /// What the sidebar badge shows: recommended bytes only.
    var smartCareSafeBytes: Int64 {
        SmartCareBuilder.headline(for: smartCareCards(startupItemCount: 0)).safeBytes
    }

    func startSmartCareScan() {
        scanEverydaySpace()
        scanStartupItems()
        if !isScanning { startOrCancelScan() }
        // A scan already running must not be restarted: that made the card
        // look finished while it was still working.
        if !isScanningDeveloperStorage { refreshDeveloperStorage() }
        refreshTrashPreview()
    }

    // MARK: - Clean all safe

    /// What the header button would clean right now. Cheap, so views can read it.
    var cleanAllCandidate: SmartCareCleanPlan {
        SmartCareCleanPlanner.plan(from: developerStorageInventory.items, xcodeIsRunning: isXcodeRunning)
    }

    var canCleanAllSafe: Bool {
        !isScanning && !isScanningDeveloperStorage && !isCleaningDeveloperStorage && !cleanAllCandidate.isEmpty
    }

    /// Builds the preview shown in the confirmation sheet. Nothing is removed.
    func prepareCleanAllSafe() {
        guard !isScanning, !isScanningDeveloperStorage, !isCleaningDeveloperStorage else { return }
        refreshXcodeRunningState()
        cleanAllResult = nil
        cleanAllPlan = SmartCareCleanPlanner.plan(from: developerStorageInventory.items, xcodeIsRunning: isXcodeRunning)
    }

    func dismissCleanAllSafe() {
        cleanAllPlan = nil
        cleanAllResult = nil
        cleanAllSummary = nil
        restoreResult = nil
    }

    /// Runs the previewed items through the existing executor. It rechecks
    /// every safety rule (Xcode lock guard, open files, simctl state) for each
    /// item at execution time, so the preview is never a permission.
    func confirmCleanAllSafe() {
        guard let plan = cleanAllPlan, !plan.isEmpty, !isCleaningDeveloperStorage else { return }
        isCleaningDeveloperStorage = true
        developerCleanupResult = nil
        let mode = deletionMode
        let items = plan.items
        Task { [weak self] in
            let result = await DeveloperStorageCleanupExecutor().execute(items: items, deletionMode: mode)
            guard let self else { return }
            self.removeCleanedDeveloperItems(result)
            self.developerCleanupResult = result
            self.cleanAllResult = result
            let summary = CleanupSummary.make(from: result, items: items)
            self.cleanAllSummary = summary
            self.restoreResult = nil
            self.lastCleanupTrashPaths = result.trashPaths
            self.recordCleanAllHistory(result: result, summary: summary)
            self.refreshTrashPreview()
            self.snapshotReleaseResult = nil
            self.snapshotReleaseErrorMessage = nil
            self.isCleaningDeveloperStorage = false
            self.selectedDeveloperStorageItemIDs = []
            self.refreshDeveloperStorage()
        }
    }

    func recordCleanAllHistory(result: DeveloperStorageCleanupResult, summary: CleanupSummary) {
        guard summary.removedCount > 0 || summary.hasProblems else { return }
        var byCard: [String: Int64] = [:]
        for line in summary.lines { byCard[line.cardID.rawValue] = line.bytes }
        recordCleanupHistoryEntry(CleanupHistoryEntry(
            bytesFreed: result.removedBytes,
            movedCount: summary.removedCount,
            skippedCount: summary.skipped.count,
            failedCount: summary.failed.count,
            bytesByCategory: [:],
            bytesByCard: byCard
        ))
    }

    /// Puts the items this run moved to the Trash back where they were.
    /// Never overwrites; anything it cannot restore stays in the Trash.
    func restoreLastCleanup() {
        guard let summary = cleanAllSummary, !summary.restorable.isEmpty, !isRestoring, restoreResult == nil else { return }
        isRestoring = true
        let items = summary.restorable
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { TrashRestorer().restore(items) }.value
            guard let self else { return }
            self.restoreResult = result
            self.isRestoring = false
            let restoredPaths = Set(result.restored.map { $0.trashURL.path })
            self.lastCleanupTrashPaths.subtract(restoredPaths)
            self.refreshTrashPreview()
            self.refreshDeveloperStorage()
        }
    }

    // MARK: - Permissions guide

    private static let permissionGuideDismissedKey = "LittleTidy.permissionGuideDismissed"

    var permissionItems: [PermissionItem] {
        PermissionGuide.items(from: fullDiskAccessSnapshot)
    }

    /// Shows the guide once, when something is not confirmed and the person
    /// has not chosen "Not now" before. It never opens System Settings itself.
    func presentPermissionGuideIfNeeded() {
        pendingPermissionGuideCheck = true
        probePermissionsAsync()
    }

    /// "Not now" and Done are remembered, so the guide does not nag at launch.
    /// It stays reachable from the cards that need access.
    func dismissPermissionGuide() {
        showPermissionGuide = false
        UserDefaults.standard.set(true, forKey: Self.permissionGuideDismissedKey)
    }

    /// Runs when the app becomes active again, for example after the person
    /// granted access in System Settings: probes each protected folder off the
    /// main thread and refreshes only the cards that just gained access.
    func recheckPermissions() {
        probePermissionsAsync()
    }

    private func probePermissionsAsync() {
        permissionProbeTask?.cancel()
        permissionProbeTask = Task { [weak self] in
            let currentSnapshot = await Task.detached(priority: .utility) {
                FullDiskAccess.probe()
            }.value
            guard !Task.isCancelled, let self else { return }

            let previousSnapshot = self.fullDiskAccessSnapshot
            self.fullDiskAccessSnapshot = currentSnapshot

            if self.pendingPermissionGuideCheck {
                self.pendingPermissionGuideCheck = false
                let dismissed = UserDefaults.standard.bool(forKey: Self.permissionGuideDismissedKey)
                if PermissionGuide.shouldPresent(items: self.permissionItems, dismissedBefore: dismissed) {
                    self.showPermissionGuide = true
                }
            }

            let trashBecameAllowed = previousSnapshot.status(for: .trash) != .allowed
                && currentSnapshot.status(for: .trash) == .allowed
            if (self.trashNeedsAccess && currentSnapshot.status(for: .trash) == .allowed) || trashBecameAllowed {
                self.refreshTrashPreview()
                if self.enableTrashWatcher {
                    // Re-arm Trash watcher once ~/.Trash access is newly granted so existing
                    // trashed apps are seeded cleanly and future uninstalls fire notifications.
                    self.updateTrashWatcherState()
                }
            }

            let backupsBecameAllowed = previousSnapshot.status(for: .iosBackups) != .allowed
                && currentSnapshot.status(for: .iosBackups) == .allowed
            let mailBecameAllowed = previousSnapshot.status(for: .mailDownloads) != .allowed
                && currentSnapshot.status(for: .mailDownloads) == .allowed
            let backupsWaiting = self.everydayResults[.iosBackups]?.problem == .needsAccess
                && currentSnapshot.status(for: .iosBackups) == .allowed
            let mailWaiting = self.everydayResults[.mailDownloads]?.problem == .needsAccess
                && currentSnapshot.status(for: .mailDownloads) == .allowed

            if backupsBecameAllowed || mailBecameAllowed || backupsWaiting || mailWaiting {
                self.scanEverydaySpace()
            }
        }
    }
}
