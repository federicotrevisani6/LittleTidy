import AppKit
import LittleTidyCore
import Observation
import SwiftUI

struct WorktreeMessageRow: Identifiable, Equatable {
    let id: UUID
    let text: String
}

@MainActor
@Observable
final class WorktreeReviewStore {
    var root: URL
    var records: [GitWorktreeRecord] = []
    var issueRows: [WorktreeMessageRow] = []
    var inspection: WorktreeInspection?
    var inspectionBlockerRows: [WorktreeMessageRow] = []
    var isWorking = false
    var isRemoving = false
    var message: String?
    @ObservationIgnored private var manager: GitWorktreeManager
    @ObservationIgnored private var operation: Task<Void, Never>?

    static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/worktrees")
    }

    init(root: URL = WorktreeReviewStore.defaultRoot) {
        self.root = root
        self.manager = GitWorktreeManager(root: root)
    }

    func switchRoot(to newRoot: URL) {
        operation?.cancel()
        operation = nil
        root = newRoot
        manager = GitWorktreeManager(root: newRoot)
        records = []
        issueRows = []
        inspection = nil
        inspectionBlockerRows = []
        isWorking = false
        isRemoving = false
        message = nil
        scan()
    }

    func scan() {
        guard !isWorking else { return }
        inspection = nil; inspectionBlockerRows = []; isWorking = true; message = nil
        operation = Task {
            defer { isWorking = false; operation = nil }
            do {
                let result = try await manager.discover()
                try Task.checkCancellation()
                records = result.worktrees
                issueRows = result.issues.enumerated().map { index, text in
                    WorktreeMessageRow(id: StableRowID.uuid(for: "issue:\(index):\(text)"), text: text)
                }
            } catch is CancellationError { message = "Scan stopped. Results may be partial." }
            catch { message = error.localizedDescription }
        }
    }
    func check(_ record: GitWorktreeRecord) {
        guard !isWorking else { return }
        isWorking = true; message = nil
        operation = Task {
            defer { isWorking = false; operation = nil }
            do {
                let inspected = try await manager.inspect(record)
                inspection = inspected
                inspectionBlockerRows = inspected.blockers.enumerated().map { index, text in
                    WorktreeMessageRow(id: StableRowID.uuid(for: "blocker:\(index):\(text)"), text: text)
                }
            }
            catch is CancellationError { message = "Check stopped." }
            catch { inspection = nil; inspectionBlockerRows = []; message = error.localizedDescription }
        }
    }
    func remove(ownerStopped: Bool) {
        guard !isWorking, let inspection else { return }
        let allowed = ScanPreferencesStore.shared.load().allowPermanentDeletion
        isWorking = true; isRemoving = true; message = nil
        operation = Task {
            defer { isWorking = false; isRemoving = false; operation = nil }
            do {
                try await manager.remove(inspection, allowPermanentDeletion: allowed, ownerStoppedConfirmed: ownerStopped)
                records.removeAll { $0.id == inspection.worktree.id }; self.inspection = nil; self.inspectionBlockerRows = []
                message = "Worktree removed through Git. Its branch remains in the repository."
            } catch { self.inspection = nil; self.inspectionBlockerRows = []; message = error.localizedDescription }
        }
    }
    func stop() { if !isRemoving { operation?.cancel() } }
}

struct WorktreeReviewView: View {
    var root: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var model = WorktreeReviewStore()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Agent Worktrees").font(.title2.weight(.semibold))
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.isRemoving)
            }
            Text(model.root.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            HStack {
                Button("Choose Folder…") { chooseFolder() }.disabled(model.isWorking)
                Button("Scan", systemImage: "arrow.clockwise") { model.scan() }.disabled(model.isWorking)
                if model.isWorking && !model.isRemoving { Button("Stop") { model.stop() } }
                Spacer()
                if model.isWorking { ProgressView(model.isRemoving ? "Removing…" : "Checking…").controlSize(.small) }
            }
            Text("Registered linked worktrees only. Nothing is selected automatically. Review each worktree and stop its owning agent before removal.")
                .font(.caption).foregroundStyle(.secondary)
            if let message = model.message { Text(message).font(.callout).foregroundStyle(Color.cleanerWarningText).textSelection(.enabled) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let inspection = model.inspection {
                        WorktreeInspectionView(inspection: inspection, blockerRows: model.inspectionBlockerRows, model: model)
                    } else {
                        if model.records.isEmpty && !model.isWorking {
                            ContentUnavailableView("No linked worktrees found", systemImage: "point.3.connected.trianglepath.dotted", description: Text("Choose a folder containing linked worktrees. Only worktrees inside the selected folder are listed; discovery is limited to four levels."))
                        }
                        ForEach(model.records, id: \.rowID) { record in WorktreeInventoryRow(record: record, model: model) }
                    }
                    ForEach(model.issueRows) { issue in Text(issue.text).font(.caption).foregroundStyle(Color.cleanerWarning).textSelection(.enabled) }
                }
            }
        }
        .padding(24).frame(width: 780, height: 560)
        .task(id: root) {
            let targetRoot = root ?? WorktreeReviewStore.defaultRoot
            if model.root != targetRoot {
                model.switchRoot(to: targetRoot)
            } else {
                model.scan()
            }
        }
        .onDisappear { model.stop() }
    }
    private func chooseFolder() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.prompt = "Inspect Worktrees"
        if panel.runModal() == .OK, let url = panel.url {
            model.switchRoot(to: url)
        }
    }
}

private struct WorktreeInventoryRow: View {
    let record: GitWorktreeRecord
    let model: WorktreeReviewStore
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(URL(fileURLWithPath: record.path).lastPathComponent).font(.headline)
                Text(record.path).font(.caption.monospaced()).textSelection(.enabled)
                Text(record.branch ?? "Detached HEAD").font(.caption).foregroundStyle(.secondary)
                if record.locked { Text("Locked · removal blocked").font(.caption).foregroundStyle(Color.cleanerWarning) }
            }
            Spacer()
            Button("Review") { model.check(record) }.disabled(model.isWorking)
            Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.path)]) }
        }.padding(14).cleanerSurface()
    }
}

private struct WorktreeInspectionView: View {
    let inspection: WorktreeInspection
    let blockerRows: [WorktreeMessageRow]
    let model: WorktreeReviewStore
    @Environment(\.openSettings) private var openSettings
    @State private var ownerStopped = false
    @State private var allowPermanentRemoval = ScanPreferencesStore.shared.load().allowPermanentDeletion
    @State private var confirmingRemoval = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Worktree review").font(.headline)
                Spacer()
                Button("Back to List") { model.inspection = nil; model.inspectionBlockerRows = [] }.disabled(model.isWorking)
            }
            Text(inspection.worktree.path).font(.caption.monospaced()).textSelection(.enabled)
            Text(inspection.worktree.branch ?? "Detached HEAD").font(.callout.bold())
            Text("Size: \(inspection.bytes.map { ByteCountFormatter.cleanerString(from: $0) } ?? "Unknown")")
            Text(inspection.gitStatus).font(.callout)
            Text(inspection.activity).font(.callout)
            ForEach(blockerRows) { blocker in Text(blocker.text).foregroundStyle(Color.cleanerWarning) }
            if !inspection.changes.isEmpty {
                Text("Changes and ignored data (up to 100 entries)").font(.headline)
                Text(inspection.changes.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled)
            }
            if inspection.canRemove {
                Toggle("I have stopped the agent and other tools using this worktree", isOn: $ownerStopped)
                Text("Git removal permanently deletes this checkout and its local worktree metadata without Trash. The named branch and committed history remain. For app-managed worktrees, archive the associated task in its owning app first; Git removal does not archive task history.")
                    .font(.caption).foregroundStyle(Color.cleanerWarning)
                if !allowPermanentRemoval {
                    Text("Enable Allow Permanent Git Worktree Removal in Settings → Deletion & Safety before using Git removal.").font(.callout)
                    Button("Open Settings") { openSettings() }
                }
                Button("Remove Worktree…", role: .destructive) { confirmingRemoval = true }
                    .disabled(!ownerStopped || model.isWorking || !allowPermanentRemoval)
            }
        }.padding(14).cleanerSurface()
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            allowPermanentRemoval = ScanPreferencesStore.shared.load().allowPermanentDeletion
        }
        .confirmationDialog("Permanently remove this worktree?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("Remove Worktree Permanently", role: .destructive) { model.remove(ownerStopped: ownerStopped) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(inspection.worktree.path)\nThe checkout will be removed through Git without Trash or force. Checks run again immediately before removal. The branch is kept.")
        }
    }
}
