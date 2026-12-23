import AppKit
import LittleTidyCore
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsTab()
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }

            PermissionsSettingsTab()
                .tabItem {
                    Label("Permissions", systemImage: "lock.shield")
                }

            NotificationsSettingsTab()
                .tabItem {
                    Label("Notifications", systemImage: "bell.badge")
                }

            ScanningSettingsTab()
                .tabItem {
                    Label("Scanning", systemImage: "slider.horizontal.3")
                }

            DeletionSafetySettingsTab()
                .tabItem {
                    Label("Deletion & Safety", systemImage: "trash.slash")
                }
        }
        .frame(width: 620, height: 520)
    }
}

// MARK: - 1. General Tab

private struct GeneralSettingsTab: View {
    @Bindable private var updaterManager = UpdaterManager.shared
    @Bindable private var physicalCleaning = PhysicalCleaningController.shared

    var body: some View {
        Form {
            Section {
                Toggle("Automatically check for updates", isOn: $updaterManager.automaticallyChecksForUpdates)

                HStack {
                    Text("Keep LittleTidy current with the latest macOS cleanup rules and safety guards.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Check for Updates…") {
                        updaterManager.checkForUpdates()
                    }
                    .controlSize(.small)
                    .disabled(!updaterManager.canCheckForUpdates)
                }
            } header: {
                Label("Software Updates", systemImage: "arrow.triangle.2.circlepath")
            }

            Section {
                Picker("Default input lock level", selection: $physicalCleaning.configuration.lockMode) {
                    ForEach(PhysicalCleaningLockMode.allCases) { mode in
                        Text(mode.shortTitle).tag(mode)
                    }
                }

                Toggle("Black out all connected displays", isOn: $physicalCleaning.configuration.blackoutScreens)
                Toggle("Also lock trackpad and mouse", isOn: $physicalCleaning.configuration.lockTrackpad)

                Picker("Safety auto-unlock timer", selection: $physicalCleaning.configuration.timeoutSeconds) {
                    ForEach(PhysicalCleaningConfiguration.supportedTimeoutSeconds, id: \.self) { seconds in
                        Text("\(seconds / 60) minute\(seconds == 60 ? "" : "s")").tag(seconds)
                    }
                }

                HStack {
                    Text("Shortcut: ⌘⇧K (Tools → Clean Keyboard & Screen). Press Esc 5× anytime to unlock.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open Cleaning Mode…") {
                        physicalCleaning.refreshPermissionStatus()
                        physicalCleaning.clearStatusMessages()
                        physicalCleaning.showSetupSheet = true
                    }
                    .controlSize(.small)
                }
            } header: {
                Label("Physical Cleaning Defaults", systemImage: "keyboard")
            }

            Section {
                Label {
                    Text("100% local and private. Scans, file paths, and diagnostics never leave your Mac.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "lock.fill")
                        .foregroundStyle(Color.cleanerSuccess)
                }
                .labelIconToTitleSpacing(8)
            } header: {
                Label("Privacy", systemImage: "hand.raised")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 2. Permissions Tab

private struct PermissionsSettingsTab: View {
    @State private var fullDiskAccessSnapshot: FullDiskAccessSnapshot = .noneConfirmed()
    private let physicalCleaning = PhysicalCleaningController.shared

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: fdaIcon)
                            .font(.title3)
                            .foregroundStyle(fdaColor)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(fdaTitle)
                                .font(.subheadline.weight(.medium))
                            Text(fdaDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if fullDiskAccessSnapshot.coverage != .full, let hint = FullDiskAccess.settingsHint {
                                Text(hint)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer()

                        Button("Open Settings…") {
                            FullDiskAccess.openPrivacySettings()
                        }
                        .controlSize(.small)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(fullDiskAccessSnapshot.areaStatuses) { entry in
                            HStack(spacing: 8) {
                                Image(systemName: areaIcon(for: entry.status))
                                    .font(.caption)
                                    .foregroundStyle(areaColor(for: entry.status))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.area.title)
                                        .font(.caption.weight(.medium))
                                    Text(entry.area.displayPath)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Text(entry.status.label)
                                    .font(.caption)
                                    .foregroundStyle(areaColor(for: entry.status))
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Label("Full Disk Access (Per-Folder)", systemImage: "internaldrive")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Image(systemName: physicalCleaning.hasSystemInputPermission ? "checkmark.seal.fill" : "keyboard")
                            .font(.title3)
                            .foregroundStyle(physicalCleaning.hasSystemInputPermission ? Color.cleanerSuccess : Color.secondary)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(physicalCleaning.hasSystemInputPermission
                                 ? "System-Wide Input Control: Allowed"
                                 : "System-Wide Input Control: Not Granted (Optional)")
                                .font(.subheadline.weight(.medium))
                            Text("Only needed if you choose System-Wide Lock in Physical Cleaning Mode to also block brightness, volume, and media keys. Standard Lock works with zero extra permissions.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        if !physicalCleaning.hasSystemInputPermission {
                            Button("Request…") {
                                physicalCleaning.requestSystemInputPermission()
                            }
                            .controlSize(.small)
                        }

                        Button("Settings…") {
                            physicalCleaning.openSystemInputPrivacySettings()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Label("Physical Cleaning Input Control", systemImage: "accessibility")
            }

            Section {
                HStack {
                    Text("macOS does not push permission updates while Settings is closed. Click Refresh if you just changed a toggle in System Settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Refresh Status") {
                        refreshAll()
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { refreshAll() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAll()
        }
    }

    private func refreshAll() {
        fullDiskAccessSnapshot = FullDiskAccess.probe()
        physicalCleaning.refreshPermissionStatus()
    }

    private var fdaIcon: String {
        switch fullDiskAccessSnapshot.coverage {
        case .full: "checkmark.seal.fill"
        case .partial: "checkmark.shield.fill"
        case .none: "exclamationmark.triangle.fill"
        }
    }

    private var fdaColor: Color {
        switch fullDiskAccessSnapshot.coverage {
        case .full: Color.cleanerSuccess
        case .partial: Color.accentColor
        case .none: Color.cleanerWarning
        }
    }

    private var fdaTitle: String {
        switch fullDiskAccessSnapshot.coverage {
        case .full: "Full Disk Access: Granted"
        case .partial(let allowed, let total): "Full Disk Access: Partial (\(allowed) of \(total) folders)"
        case .none: "Full Disk Access: Not Granted"
        }
    }

    private var fdaDescription: String {
        switch fullDiskAccessSnapshot.coverage {
        case .full:
            "LittleTidy can inspect Trash, device backups, Mail downloads, and application caches."
        case .partial:
            "On macOS 27.3+, you can grant access only to specific folders. Restricted folders simply show \"Needs access\"."
        case .none:
            "Grant Full Disk Access (or per-folder access on macOS 27.3+) to inspect Trash, backups, and Mail attachments."
        }
    }

    private func areaIcon(for status: FolderAccessStatus) -> String {
        switch status {
        case .allowed: "checkmark.circle.fill"
        case .denied, .unknown: "lock.fill"
        case .notPresent: "minus.circle"
        }
    }

    private func areaColor(for status: FolderAccessStatus) -> Color {
        switch status {
        case .allowed: Color.cleanerSuccess
        case .denied, .unknown: Color.cleanerWarning
        case .notPresent: .secondary
        }
    }
}

// MARK: - Shared Settings Preferences Model

@MainActor
@Observable
private final class SettingsPreferencesModel {
    private let store: ScanPreferencesStore

    var enableTrashWatcher: Bool {
        didSet {
            guard enableTrashWatcher != oldValue else { return }
            persist()
        }
    }
    var includeHiddenFiles: Bool {
        didSet {
            guard includeHiddenFiles != oldValue else { return }
            persist()
        }
    }
    var includeSystemFolders: Bool {
        didSet {
            guard includeSystemFolders != oldValue else { return }
            persist()
        }
    }
    var includeRelatedAppData: Bool {
        didSet {
            guard includeRelatedAppData != oldValue else { return }
            persist()
        }
    }
    var minimumDuplicateSize: Int64 {
        didSet {
            guard minimumDuplicateSize != oldValue else { return }
            persist()
        }
    }
    var largeFileThreshold: Int64 {
        didSet {
            guard largeFileThreshold != oldValue else { return }
            persist()
        }
    }
    var deletionMode: DeletionMode {
        didSet {
            guard deletionMode != oldValue else { return }
            if deletionMode == .permanentDelete && !allowPermanentDeletion {
                allowPermanentDeletion = true
            }
            persist()
        }
    }
    var allowPermanentDeletion: Bool {
        didSet {
            guard allowPermanentDeletion != oldValue else { return }
            persist()
        }
    }

    init(store: ScanPreferencesStore = .shared) {
        self.store = store
        let loaded = store.load()
        self.enableTrashWatcher = loaded.enableTrashWatcher
        self.includeHiddenFiles = loaded.includeHiddenFiles
        self.includeSystemFolders = loaded.includeSystemFolders
        self.includeRelatedAppData = loaded.includeRelatedAppData
        self.minimumDuplicateSize = loaded.minimumDuplicateSize
        self.largeFileThreshold = loaded.largeFileThreshold
        self.deletionMode = loaded.deletionMode
        self.allowPermanentDeletion = loaded.allowPermanentDeletion
    }

    func resetScanRulesToDefaults() {
        minimumDuplicateSize = ScanPreferences.default.minimumDuplicateSize
        largeFileThreshold = ScanPreferences.default.largeFileThreshold
        includeHiddenFiles = ScanPreferences.default.includeHiddenFiles
        includeSystemFolders = ScanPreferences.default.includeSystemFolders
        includeRelatedAppData = ScanPreferences.default.includeRelatedAppData
        persist()
    }

    private func persist() {
        var prefs = store.load()
        prefs.enableTrashWatcher = enableTrashWatcher
        prefs.includeHiddenFiles = includeHiddenFiles
        prefs.includeSystemFolders = includeSystemFolders
        prefs.includeRelatedAppData = includeRelatedAppData
        prefs.minimumDuplicateSize = minimumDuplicateSize
        prefs.largeFileThreshold = largeFileThreshold
        prefs.deletionMode = deletionMode
        prefs.allowPermanentDeletion = allowPermanentDeletion
        store.save(prefs)
    }
}

// MARK: - 3. Notifications Tab (with Live Audit)

private struct NotificationsSettingsTab: View {
    private struct AuditTaskID: Equatable {
        let trashWatcherEnabled: Bool
        let activationTick: Int
    }

    @State private var prefsModel = SettingsPreferencesModel()
    @State private var report: NotificationDiagnosticReport?
    @State private var isChecking = false
    @State private var isSendingTest = false
    @State private var testFeedback: (message: String, severity: NotificationDiagnosticSeverity)?
    @State private var activationTick = 0
    @State private var previousWatcherEnabled: Bool?

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Watch Trash for uninstalled applications", isOn: $prefsModel.enableTrashWatcher)

                    Text("When an app is moved to ~/.Trash, LittleTidy checks ~/Library for exact bundle-ID leftovers (Application Support, Caches, Preferences, Containers) and alerts you to review them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } header: {
                Label("App Uninstaller Alerts", systemImage: "trash")
            }

            Section {
                if let report {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: icon(for: report.severity))
                                .font(.title3)
                                .foregroundStyle(color(for: report.severity))

                            VStack(alignment: .leading, spacing: 3) {
                                Text(report.headline)
                                    .font(.subheadline.weight(.semibold))
                                Text(report.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(report.checks, id: \.rowID) { check in
                                HStack(spacing: 8) {
                                    Image(systemName: checkIcon(for: check.severity))
                                        .font(.caption)
                                        .foregroundStyle(color(for: check.severity))
                                    Text(check.title)
                                        .font(.caption.weight(.medium))
                                    Spacer()
                                    Text(check.value)
                                        .font(.caption)
                                        .foregroundStyle(check.severity == .healthy ? Color.cleanerSuccess : color(for: check.severity))
                                }
                            }
                        }

                        Divider()

                        HStack(spacing: 8) {
                            if report.authorizationStatus == .notDetermined {
                                Button("Enable Notifications") {
                                    Task { @MainActor in
                                        _ = await AppUninstallNotificationManager.shared.requestAuthorization()
                                        await runAudit()
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }

                            Button("Open Notification Settings…") {
                                AppUninstallNotificationManager.shared.openNotificationSettings()
                            }
                            .controlSize(.small)

                            Button(isSendingTest ? "Sending…" : "Send Test Notification") {
                                sendTest()
                            }
                            .controlSize(.small)
                            .disabled(isSendingTest)

                            Spacer()

                            Button("Re-check") {
                                Task { await runAudit() }
                            }
                            .controlSize(.small)
                            .disabled(isChecking)
                        }

                        if let testFeedback {
                            Label {
                                Text(testFeedback.message)
                                    .fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: icon(for: testFeedback.severity))
                            }
                            .font(.caption)
                            .foregroundStyle(color(for: testFeedback.severity))
                            .labelIconToTitleSpacing(6)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(color(for: testFeedback.severity).opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    ProgressView("Auditing notification delivery…")
                        .controlSize(.small)
                }
            } header: {
                Label("Notification Health Audit", systemImage: "stethoscope")
            }
        }
        .formStyle(.grouped)
        .task(id: AuditTaskID(trashWatcherEnabled: prefsModel.enableTrashWatcher, activationTick: activationTick)) {
            let enabled = prefsModel.enableTrashWatcher
            let turnedOnByUser = previousWatcherEnabled == false && enabled
            previousWatcherEnabled = enabled
            if turnedOnByUser {
                _ = await AppUninstallNotificationManager.shared.requestAuthorization()
            }
            await runAudit()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            activationTick += 1
        }
    }

    private func runAudit() async {
        isChecking = true
        defer { isChecking = false }
        let trashStatus = FullDiskAccess.probe().status(for: .trash)
        report = await AppUninstallNotificationManager.shared.diagnose(
            trashAccessStatus: trashStatus,
            trashWatcherEnabled: prefsModel.enableTrashWatcher
        )
    }

    private func sendTest() {
        isSendingTest = true
        testFeedback = nil
        Task { @MainActor in
            let outcome = await AppUninstallNotificationManager.shared.postTestNotificationWithDiagnostics()
            isSendingTest = false
            await runAudit()
            switch outcome {
            case .deliveredBanner:
                testFeedback = (
                    "Test notification delivered. Check the top-right corner of your screen (or disable Focus / Do Not Disturb if hidden).",
                    .healthy
                )
            case .deliveredWithoutBanner(let reason):
                testFeedback = (reason, .warning)
            case .blocked(let reason), .failed(let reason):
                testFeedback = (reason, .error)
            }
        }
    }

    private func icon(for severity: NotificationDiagnosticSeverity) -> String {
        switch severity {
        case .healthy: "checkmark.seal.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    private func checkIcon(for severity: NotificationDiagnosticSeverity) -> String {
        switch severity {
        case .healthy: "checkmark.circle.fill"
        case .warning: "exclamationmark.circle.fill"
        case .error: "xmark.circle.fill"
        }
    }

    private func color(for severity: NotificationDiagnosticSeverity) -> Color {
        switch severity {
        case .healthy: Color.cleanerSuccess
        case .warning: Color.cleanerWarning
        case .error: Color.cleanerDanger
        }
    }
}

// MARK: - 4. Scanning Tab

private struct ScanningSettingsTab: View {
    @State private var prefsModel = SettingsPreferencesModel()

    var body: some View {
        Form {
            Section {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                    GridRow {
                        Text("Duplicate minimum size")
                            .font(.subheadline)
                        Stepper(
                            ByteCountFormatter.cleanerString(from: prefsModel.minimumDuplicateSize),
                            value: $prefsModel.minimumDuplicateSize,
                            in: 0...100_000_000,
                            step: 500_000
                        )
                        .controlSize(.small)
                    }

                    GridRow {
                        Text("Large file threshold")
                            .font(.subheadline)
                        Stepper(
                            ByteCountFormatter.cleanerString(from: prefsModel.largeFileThreshold),
                            value: $prefsModel.largeFileThreshold,
                            in: 1_000_000...20_000_000_000,
                            step: 100_000_000
                        )
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Label("Size Thresholds", systemImage: "ruler")
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Include dotfiles and hidden items in general scans", isOn: $prefsModel.includeHiddenFiles)

                    Toggle("Scan system-level temporary and Library caches", isOn: $prefsModel.includeSystemFolders)

                    Toggle("Include exact bundle-ID related data when uninstalling apps", isOn: $prefsModel.includeRelatedAppData)
                }
                .padding(.vertical, 4)
            } header: {
                Label("Scan Scope", systemImage: "magnifyingglass")
            }

            Section {
                HStack {
                    Spacer()
                    Button("Reset Scan Rules to Defaults") {
                        prefsModel.resetScanRulesToDefaults()
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - 5. Deletion & Safety Tab

private struct DeletionSafetySettingsTab: View {
    @State private var prefsModel = SettingsPreferencesModel()
    @State private var showForceDeleteTool = false
    @State private var droppedURLsToForceDelete: [URL] = []
    @State private var showingForceDeleteConfirmation = false
    @State private var forceDeleteResultMessage: String?
    @State private var forceDeleteHadProblems = false
    @State private var isForceDeleteTargeted = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Default Deletion Mode", selection: $prefsModel.deletionMode) {
                        Text("Move to Trash (Safe, Reversible)").tag(DeletionMode.moveToTrash)
                        Text("Permanently Delete (Skip Trash)").tag(DeletionMode.permanentDelete)
                    }
                    .pickerStyle(.radioGroup)

                    if prefsModel.deletionMode == .permanentDelete {
                        Label {
                            Text("Warning: Skipping Trash permanently erases files immediately. This cannot be undone.")
                                .font(.caption.weight(.medium))
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                        }
                        .foregroundStyle(Color.cleanerDanger)
                        .labelIconToTitleSpacing(8)
                        .padding(10)
                        .background(Color.cleanerDanger.opacity(0.1))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        Text("Files move to the macOS Trash via FileManager.trashItem and can be restored.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Label("Deletion Method", systemImage: "trash")
            }

            Section {
                Toggle("Allow Permanent Deletion in Deep Cleaning, Git Worktrees & Force Delete", isOn: $prefsModel.allowPermanentDeletion)
                    .disabled(prefsModel.deletionMode == .permanentDelete)
                Text("Enables the opt-in permanent delete option in Deep Cleaning Mode, Git worktree removal, and the Force Delete tool below. Regular scans still follow your default deletion mode above.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Label("Advanced Opt-In", systemImage: "exclamationmark.shield")
            }

            Section {
                DisclosureGroup("Instant Force Delete Tool (Bypass Trash)", isExpanded: $showForceDeleteTool) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(prefsModel.allowPermanentDeletion
                            ? "Drop files or folders here to delete them immediately, without the Trash. Items that are open or protected are kept."
                            : "Turn on Allow Permanent Deletion above to use this tool.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        ZStack {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6]))
                                .foregroundStyle(isForceDeleteTargeted ? Color.cleanerDanger : Color.secondary.opacity(0.4))
                                .background(isForceDeleteTargeted ? Color.cleanerDanger.opacity(0.08) : Color.primary.opacity(0.02))

                            HStack(spacing: 12) {
                                Image(systemName: "flame.fill")
                                    .font(.title3)
                                    .foregroundStyle(Color.cleanerDanger)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Force Delete Files / Folders")
                                        .font(.subheadline.weight(.semibold))
                                    Text("Drop files here or click to choose")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Button("Choose Files…") {
                                    chooseFilesToForceDelete()
                                }
                                .controlSize(.small)
                            }
                            .padding(12)
                        }
                        .frame(height: 64)
                        .disabled(!prefsModel.allowPermanentDeletion)
                        .onDrop(of: [.fileURL], isTargeted: $isForceDeleteTargeted) { providers in
                            handleDropForForceDelete(providers: providers)
                        }

                        if let message = forceDeleteResultMessage {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(forceDeleteHadProblems ? Color.cleanerWarning : Color.cleanerSuccess)
                        }
                    }
                    .padding(.top, 6)
                }
            } header: {
                Label("Danger Zone", systemImage: "flame")
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Always-On Safety Guards", systemImage: "lock.shield.fill")
                        .font(.subheadline.weight(.semibold))
                    Text("• Fail-closed open-file checks (lsof) and Xcode lock guard\n• Official tools only: xcrun simctl for Simulators, brew for Homebrew, tmutil for snapshots\n• Protected OS paths, CoreDevice mounts, Group Containers, and symlinks are never deleted")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            } header: {
                Label("Safety Policy", systemImage: "shield.lefthalf.filled")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Permanently delete \(droppedURLsToForceDelete.count) item\(droppedURLsToForceDelete.count == 1 ? "" : "s")?",
            isPresented: $showingForceDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Permanently Delete", role: .destructive) {
                executeImmediateForceDelete(urls: droppedURLsToForceDelete)
            }
            Button("Cancel", role: .cancel) {
                droppedURLsToForceDelete = []
            }
        } message: {
            Text("These items will be erased immediately from disk, skipping the Trash. This operation cannot be undone.")
        }
    }

    private func chooseFilesToForceDelete() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Select to Force Delete"
        if panel.runModal() == .OK {
            droppedURLsToForceDelete = panel.urls
            if !droppedURLsToForceDelete.isEmpty {
                showingForceDeleteConfirmation = true
            }
        }
    }

    private func handleDropForForceDelete(providers: [NSItemProvider]) -> Bool {
        guard prefsModel.allowPermanentDeletion else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                if Task.isCancelled { return }
                if let url = await withCheckedContinuation({ (continuation: CheckedContinuation<URL?, Never>) in
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        continuation.resume(returning: url)
                    }
                }) {
                    urls.append(url)
                }
            }
            if !urls.isEmpty {
                self.droppedURLsToForceDelete = urls
                self.showingForceDeleteConfirmation = true
            }
        }
        return true
    }

    private func executeImmediateForceDelete(urls: [URL]) {
        let allowed = prefsModel.allowPermanentDeletion
        Task {
            let result = await DeepCleaningExecutor(pickedItems: urls).execute(
                entries: urls.map { StorageFolderEntry(path: $0.path, kind: .unclassified, canExplore: false) },
                deletionMode: .permanentDelete,
                allowPermanentDeletion: allowed
            )
            let kept = result.skipped + result.failed
            forceDeleteHadProblems = !kept.isEmpty
            forceDeleteResultMessage = (["Permanently deleted \(result.removed.count) of \(urls.count) items."]
                + kept.map { "\($0.name) was kept: \($0.message)" }).joined(separator: "\n")
            droppedURLsToForceDelete = []
        }
    }
}
