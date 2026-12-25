import AppKit
import LittleTidyCore
import Observation
import SwiftUI

@MainActor
@Observable
final class StorageBrowserStore {
    var root: StorageLocation
    var path: String
    var requestID = UUID()
    var entries: [StorageFolderEntry] = []
    var isLoading = false
    var message: String?
    var hasLoaded = false
    var isStopped = false

    // Deep Cleaning state
    var deepCleaningEnabled = false
    var showHiddenOnly = false
    var stagedPaths: Set<String> = []
    var openFileSnapshot: OpenFileSnapshot?
    var isCheckingOpenFiles = false
    var isExecutingCleanup = false
    var lastExecutionResult: DeepCleaningExecutionResult?
    var lastRestoreResult: TrashRestoreResult?

    @ObservationIgnored private var explorer: FolderExplorer
    @ObservationIgnored private var configuredRootPath: String?

    init(
        root: StorageLocation = StorageFolderBrowser.defaultDeepCleaningRoot,
        startInDeepCleaning: Bool = false
    ) {
        self.root = root
        self.path = root.path
        self.deepCleaningEnabled = startInDeepCleaning
        self.explorer = FolderExplorer(allowedRoots: [URL(fileURLWithPath: root.path)])
    }

    func configure(root newRoot: StorageLocation, startInDeepCleaning: Bool) {
        guard configuredRootPath != newRoot.path else { return }
        configuredRootPath = newRoot.path
        deepCleaningEnabled = startInDeepCleaning
        switchRoot(to: newRoot)
    }

    subscript(stagedPath path: String) -> Bool {
        get { stagedPaths.contains(path) }
        set {
            let currentlyStaged = stagedPaths.contains(path)
            guard newValue != currentlyStaged,
                  let entry = entries.first(where: { $0.path == path }) else { return }
            toggleStage(entry)
        }
    }

    func filteredEntries(matching searchText: String) -> [StorageFolderEntry] {
        entries.filter { entry in
            if showHiddenOnly && !entry.isHidden { return false }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !query.isEmpty {
                return entry.name.localizedCaseInsensitiveContains(query)
            }
            return true
        }
    }

    var stagedEntries: [StorageFolderEntry] {
        entries.filter { stagedPaths.contains($0.path) }
    }

    var stagedBytes: Int64 {
        stagedEntries.reduce(0) { $0 + ($1.bytes ?? 0) }
    }

    func assessment(for entry: StorageFolderEntry) -> DeepCleaningAssessment {
        DeepCleaningPolicy.assess(entry: entry, openFiles: openFileSnapshot)
    }

    func switchRoot(to location: StorageLocation) {
        root = location
        explorer = FolderExplorer(allowedRoots: [URL(fileURLWithPath: location.path)])
        open(location.path)
    }

    func open(_ path: String) {
        self.path = path
        isStopped = false
        hasLoaded = false
        entries = []
        stagedPaths = []
        message = nil
        requestID = UUID()
    }

    func stop() {
        isStopped = true
        isLoading = false
        requestID = UUID()
        message = "Stopped. Sizes shown are partial."
    }

    func toggleStage(_ entry: StorageFolderEntry) {
        let info = assessment(for: entry)
        guard info.canStageForDeletion else { return }
        if stagedPaths.contains(entry.path) {
            stagedPaths.remove(entry.path)
        } else {
            stagedPaths.insert(entry.path)
        }
    }

    func clearStaging() {
        stagedPaths.removeAll()
    }

    func refreshOpenFiles() async {
        guard !isCheckingOpenFiles else { return }
        isCheckingOpenFiles = true
        defer { isCheckingOpenFiles = false }
        openFileSnapshot = await DeveloperToolActivityChecker().openFileSnapshot()
    }

    func executeStagedCleanup(permanentDelete: Bool) async {
        let targets = stagedEntries
        guard !targets.isEmpty, !isExecutingCleanup else { return }
        isExecutingCleanup = true
        lastRestoreResult = nil
        defer { isExecutingCleanup = false }

        let allowPermanent = ScanPreferencesStore.shared.load().allowPermanentDeletion
        let mode: DeletionMode = (permanentDelete && allowPermanent) ? .permanentDelete : .moveToTrash
        let executor = DeepCleaningExecutor(allowedRoots: [URL(fileURLWithPath: root.path)])
        let result = await executor.execute(
            entries: targets,
            deletionMode: mode,
            allowPermanentDeletion: allowPermanent
        )
        lastExecutionResult = result

        let removedPaths = Set(result.removed.map(\.path))
        if !removedPaths.isEmpty {
            entries.removeAll { removedPaths.contains($0.path) }
            stagedPaths.subtract(removedPaths)
        }
    }

    func restoreLastTrashedItems() async {
        guard let result = lastExecutionResult, !result.restorable.isEmpty else { return }
        let items = result.restorable
        let restored = await Task.detached(priority: .userInitiated) {
            TrashRestorer().restore(items)
        }.value
        lastRestoreResult = restored
        if !restored.restored.isEmpty {
            open(path)
        }
    }

    func load() async {
        guard !isStopped else { return }
        let id = requestID, current = path
        isLoading = true; message = nil
        defer { if requestID == id { isLoading = false; hasLoaded = true } }
        do {
            let listing = try await explorer.list(at: URL(fileURLWithPath: current))
            try Task.checkCancellation()
            guard requestID == id else { return }
            entries = listing.entries
            if listing.isTruncated { message = "Showing the first 250 entries. Other entries have not been measured." }
            let deadline = Date().addingTimeInterval(60)
            for entry in listing.entries {
                try Task.checkCancellation()
                guard requestID == id else { return }
                if Date() > deadline {
                    message = "Measurement paused after one minute. Some sizes remain unknown; open a smaller folder to continue."
                    break
                }
                let measured: StorageFolderEntry
                do { measured = try await explorer.measure(entry) }
                catch is CancellationError { throw CancellationError() }
                catch { var failed = entry; failed.issue = error.localizedDescription; measured = failed }
                try Task.checkCancellation()
                guard requestID == id else { return }
                if let index = entries.firstIndex(where: { $0.id == entry.id }) { entries[index] = measured }
            }
            entries.sort {
                if $0.bytes == $1.bytes { return $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                return ($0.bytes ?? -1) > ($1.bytes ?? -1)
            }
        } catch is CancellationError { }
        catch { if requestID == id { message = error.localizedDescription } }
    }
}

struct StorageFolderBrowser: View {
    let root: StorageLocation
    var startInDeepCleaning = false

    @Environment(\.dismiss) private var dismiss
    @State private var model = StorageBrowserStore()
    @State private var searchText = ""
    @State private var showingWorktrees = false
    @State private var showingConfirmSheet = false

    static var defaultDeepCleaningRoot: StorageLocation {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return StorageLocation(
            name: "Home",
            path: home.path,
            explanation: "Explore your home directory, hidden dotfiles, and Library folders."
        )
    }

    private var quickLocations: [StorageLocation] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [(String, String)] = [
            ("Home (~)", home.path),
            ("~/Library", home.appendingPathComponent("Library").path),
            ("App Support", home.appendingPathComponent("Library/Application Support").path),
            ("Caches", home.appendingPathComponent("Library/Caches").path),
            ("~/.local", home.appendingPathComponent(".local").path),
            ("Downloads", home.appendingPathComponent("Downloads").path)
        ]
        return candidates.compactMap { name, path in
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return StorageLocation(name: name, path: path, explanation: "")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.deepCleaningEnabled ? "Deep Cleaning Explorer" : "Explore Storage")
                        .font(.title2.weight(.semibold))
                    Text(model.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(Color.cleanerSecondaryText)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Toggle("Deep Cleaning Mode", isOn: $model.deepCleaningEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            // Quick-jump clutter roots + folder picker
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(quickLocations, id: \.rowID) { loc in
                        Button(loc.name) {
                            model.switchRoot(to: loc)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(model.root.path == loc.path ? Color.accentColor : nil)
                    }
                    Button("Choose Folder…", systemImage: "folder") {
                        chooseCustomRoot()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Button("Back", systemImage: "arrow.up") {
                    model.open(URL(fileURLWithPath: model.path).deletingLastPathComponent().path)
                }
                .disabled(model.path == model.root.path)

                Button(model.isLoading ? "Stop" : "Refresh", systemImage: model.isLoading ? "stop.circle" : "arrow.clockwise") {
                    if model.isLoading { model.stop() } else { model.open(model.path) }
                }

                Button("Review Worktrees…") { showingWorktrees = true }

                Button(model.isCheckingOpenFiles ? "Checking Open Files…" : "Check Open Files", systemImage: "eye") {
                    Task { await model.refreshOpenFiles() }
                }
                .disabled(model.isCheckingOpenFiles)

                Spacer()

                TextField("Filter by name…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)

                Toggle("Hidden only", isOn: $model.showHiddenOnly)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
            }

            if model.deepCleaningEnabled {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.cleanerWarning)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Deep Cleaning Mode Active — File-by-file manual cleanup")
                            .font(.subheadline.weight(.semibold))
                        Text("Review each item's risk and warnings before staging. Protected macOS paths, CoreDevice, CoreSimulator, Homebrew, and symlinks stay blocked. Open files are skipped automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(10)
                .background(Color.cleanerWarning.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.cleanerWarning.opacity(0.45), lineWidth: 1)
                )
            } else {
                Text("Read-only exploration. Turn on Deep Cleaning Mode above to stage individual files or hidden folders with safety warnings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if model.isLoading {
                ProgressView("Measuring folder contents…")
                    .controlSize(.small)
            }

            if let message = model.message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(Color.cleanerWarning)
                    .textSelection(.enabled)
            }

            if let result = model.lastExecutionResult {
                DeepCleaningResultBanner(
                    result: result,
                    restoreResult: model.lastRestoreResult,
                    model: model
                )
            }

            StorageFolderEntriesList(model: model, searchText: searchText)

            if model.deepCleaningEnabled && !model.stagedEntries.isEmpty {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(counted(model.stagedEntries.count, "item")) staged")
                            .font(.headline)
                        Text(ByteCountFormatter.cleanerString(from: model.stagedBytes))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Clear Selection") {
                        model.clearStaging()
                    }
                    Button("Review & Clean…") {
                        showingConfirmSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.cleanerDanger)
                    .disabled(model.isExecutingCleanup)
                }
                .padding(12)
                .cleanerSubtleSurface()
            }
        }
        .padding(24)
        .frame(width: 880, height: 640)
        .sheet(isPresented: $showingWorktrees) {
            WorktreeReviewView(root: URL(fileURLWithPath: model.path))
        }
        .sheet(isPresented: $showingConfirmSheet) {
            DeepCleaningConfirmSheet(model: model)
        }
        .task(id: root.path) {
            model.configure(root: root, startInDeepCleaning: startInDeepCleaning)
        }
        .task(id: model.requestID) { await model.load() }
        .task(id: model.deepCleaningEnabled) {
            if !model.deepCleaningEnabled {
                model.clearStaging()
            } else if model.openFileSnapshot == nil {
                await model.refreshOpenFiles()
            }
        }
    }

    private func chooseCustomRoot() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "Explore Folder"
        if panel.runModal() == .OK, let url = panel.url {
            model.switchRoot(to: StorageLocation(name: url.lastPathComponent, path: url.path, explanation: ""))
        }
    }
}

private struct StorageFolderEntriesList: View {
    let model: StorageBrowserStore
    let searchText: String

    var body: some View {
        let entries = model.filteredEntries(matching: searchText)
        let showEmpty = model.hasLoaded && entries.isEmpty && model.message == nil
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(entries, id: \.rowID) { entry in
                    StorageFolderRow(entry: entry, model: model)
                }
            }
        }
        .overlay {
            ContentUnavailableView(
                model.entries.isEmpty ? "No entries" : "No matching entries",
                systemImage: "folder",
                description: Text(model.entries.isEmpty ? "This folder is empty." : "Try clearing your search or Hidden-only filter.")
            )
            .opacity(showEmpty ? 1 : 0)
            .allowsHitTesting(showEmpty)
            .accessibilityHidden(!showEmpty)
        }
    }
}

private struct StorageFolderRow: View {
    let entry: StorageFolderEntry
    @Bindable var model: StorageBrowserStore

    var body: some View {
        let assessment = model.assessment(for: entry)

        HStack(alignment: .top, spacing: 12) {
            if model.deepCleaningEnabled {
                Toggle("", isOn: $model[stagedPath: entry.path])
                .labelsHidden()
                .toggleStyle(.checkbox)
                .disabled(!assessment.canStageForDeletion)
                .padding(.top, 3)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(.headline)
                        .textSelection(.enabled)
                    if entry.isHidden {
                        SmartCareChip(text: "Hidden", tint: Color.cleanerSecondaryText, fill: Color.secondary)
                    }
                    if model.deepCleaningEnabled {
                        DeepCleaningRiskChip(risk: assessment.risk)
                    }
                    if assessment.hasOpenFiles {
                        SmartCareChip(text: "In use", tint: Color.cleanerDangerText, fill: Color.cleanerDanger)
                    }
                }

                Text(entry.kind.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.cleanerInfoText)

                if model.deepCleaningEnabled {
                    ForEach(assessment.warnings, id: \.self) { warning in
                        Text("• \(warning)")
                            .font(.caption)
                            .foregroundStyle(assessment.risk == .blocked || assessment.risk == .high ? Color.cleanerWarningText : Color.cleanerSecondaryText)
                    }
                    if let guidance = assessment.alternativeGuidance {
                        Text(guidance)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.accentColor)
                    }
                } else {
                    Text(entry.kind.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let issue = entry.issue {
                    Text(issue)
                        .font(.caption)
                        .foregroundStyle(Color.cleanerWarning)
                        .lineLimit(2)
                        .help(issue)
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 8) {
                Text(entry.bytes.map { ByteCountFormatter.cleanerString(from: $0) } ?? "Unknown")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .fixedSize()
                HStack(spacing: 6) {
                    if entry.canExplore {
                        Button("Open") { model.open(entry.path) }
                            .controlSize(.small)
                    }
                    Button("Reveal") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(14)
        .cleanerSurface()
    }
}

private struct DeepCleaningRiskChip: View {
    let risk: DeepCleaningRisk

    private var tint: Color {
        switch risk {
        case .low: Color.cleanerSuccessText
        case .medium: Color.cleanerWarningText
        case .high: Color.cleanerDangerText
        case .blocked: Color.cleanerSecondaryText
        }
    }

    private var fill: Color {
        switch risk {
        case .low: Color.cleanerSuccess
        case .medium: Color.cleanerWarning
        case .high: Color.cleanerDanger
        case .blocked: Color.secondary
        }
    }

    var body: some View {
        SmartCareChip(text: risk.title, tint: tint, fill: fill)
    }
}

private struct DeepCleaningConfirmRow: View {
    let entry: StorageFolderEntry
    let model: StorageBrowserStore

    var body: some View {
        let info = model.assessment(for: entry)
        SmartCarePanel(
            edge: info.risk == .high ? Color.cleanerDanger.opacity(0.55) : nil,
            tint: info.risk == .high ? Color.cleanerDanger : nil
        ) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(entry.name).font(.headline)
                    Spacer()
                    Text(entry.bytes.map { ByteCountFormatter.cleanerString(from: $0) } ?? "Unknown")
                        .font(.callout.monospacedDigit())
                }
                Text(entry.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(Color.cleanerSecondaryText)
                    .textSelection(.enabled)
                ForEach(info.warnings, id: \.self) { warning in
                    Text("• \(warning)")
                        .font(.caption)
                        .foregroundStyle(info.risk == .high ? Color.cleanerWarning : Color.cleanerSecondaryText)
                }
            }
        }
    }
}

private struct DeepCleaningConfirmSheet: View {
    let model: StorageBrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var usePermanentDelete = false

    private var allowPermanentInSettings: Bool {
        ScanPreferencesStore.shared.load().allowPermanentDeletion
    }

    var body: some View {
        let targets = model.stagedEntries
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                SmartCareTile(
                    symbol: usePermanentDelete ? "flame.fill" : "trash",
                    tint: usePermanentDelete ? Color.cleanerDanger : Color.cleanerWarning,
                    fill: (usePermanentDelete ? Color.cleanerDanger : Color.cleanerWarning).opacity(0.16),
                    size: 42
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(usePermanentDelete ? "Permanently delete \(counted(targets.count, "item"))?" : "Move \(counted(targets.count, "item")) to the Trash?")
                        .font(.title2.weight(.semibold))
                    Text("Total measured size: \(ByteCountFormatter.cleanerString(from: model.stagedBytes)). Open-file checks run again immediately before removal.")
                        .font(.callout)
                        .foregroundStyle(Color.cleanerSecondaryText)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(targets, id: \.rowID) { entry in
                        DeepCleaningConfirmRow(entry: entry, model: model)
                    }
                }
            }
            .frame(maxHeight: 280)

            if allowPermanentInSettings {
                Toggle("Permanently delete immediately (bypass Trash — cannot be undone)", isOn: $usePermanentDelete)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(usePermanentDelete ? Color.cleanerDanger : .primary)
            } else {
                Text("Items move to the macOS Trash so you can restore them. (Permanent deletion is disabled in Settings → Deletion & Safety.)")
                    .font(.caption)
                    .foregroundStyle(Color.cleanerSecondaryText)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(usePermanentDelete ? "Permanently Delete" : "Move to Trash") {
                    let permanent = usePermanentDelete
                    dismiss()
                    Task {
                        await model.executeStagedCleanup(permanentDelete: permanent)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(usePermanentDelete ? Color.cleanerDanger : Color.accentColor)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 600)
    }
}

private struct DeepCleaningResultBanner: View {
    let result: DeepCleaningExecutionResult
    let restoreResult: TrashRestoreResult?
    let model: StorageBrowserStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let blocked = result.blockedReason {
                    Label(blocked, systemImage: "hand.raised.fill")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(Color.cleanerDanger)
                } else {
                    Label(
                        "Removed \(counted(result.removed.count, "item")) (\(ByteCountFormatter.cleanerString(from: result.reclaimedBytes))) · \(result.skipped.count) skipped · \(result.failed.count) failed",
                        systemImage: result.failed.isEmpty && result.skipped.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(result.failed.isEmpty ? Color.cleanerSuccess : Color.cleanerWarning)
                }
                Spacer()
                if !result.restorable.isEmpty && restoreResult == nil {
                    Button("Restore from Trash") {
                        Task { await model.restoreLastTrashedItems() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button("Dismiss") {
                    model.lastExecutionResult = nil
                    model.lastRestoreResult = nil
                }
                .buttonStyle(.plain)
                    .font(.caption)
            }

            if let restoreResult {
                Text("Restored \(counted(restoreResult.restored.count, "item")); \(restoreResult.notRestored.count) could not be restored.")
                    .font(.caption)
                    .foregroundStyle(Color.cleanerSuccess)
            }

            ForEach(result.skipped + result.failed, id: \.rowID) { item in
                Text("• \(item.reportLine)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .cleanerSubtleSurface()
    }
}
