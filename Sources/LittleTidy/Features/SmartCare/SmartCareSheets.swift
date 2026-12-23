import LittleTidyCore
import SwiftUI

// MARK: - Empty the Trash

/// The Trash's own confirmation. Emptying is permanent, so this sheet is
/// separate from every other cleanup flow and Cancel is its default.
struct TrashEmptySheet: View {
    let store: ScanReviewStore
    @Environment(\.dismiss) private var dismiss

    private var preview: TrashEmptyPreview? { store.trashPreview }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "trash.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color.cleanerDanger, in: Circle())
                    .accessibilityHidden(true)
                Text("Empty the Trash?").font(.title2.weight(.semibold))
            }

            if store.isEmptyingTrash {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Emptying the Trash…")
                }
            } else if let result = store.trashEmptyResult {
                TrashEmptyResultView(result: result)
            } else if let preview {
                TrashEmptyConfirmView(preview: preview)
            }

            HStack {
                Spacer()
                if store.trashEmptyResult != nil {
                    Button("Done") { close() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { close() }.keyboardShortcut(.defaultAction)
                    Button(role: .destructive) { store.emptyTrash() } label: {
                        Label("Empty Trash", systemImage: "trash")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.cleanerDanger)
                    .disabled(store.isEmptyingTrash || (preview?.items.isEmpty ?? true))
                }
            }
        }
        .padding(24)
        .frame(width: 480)
        // The list may date from an older scan: show what is there now.
        .task { await store.refreshTrashPreviewAsync() }
    }

    private func close() {
        store.trashEmptyResult = nil
        dismiss()
    }
}

private struct TrashEmptyConfirmView: View {
    let preview: TrashEmptyPreview

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(preview.items.count) items, \(ByteCountFormatter.cleanerString(from: preview.totalBytes)). This cannot be undone.")
                .fontWeight(.semibold)
            if preview.fromLastCleanupCount > 0 {
                SmartCarePanel(edge: Color.cleanerDanger, tint: Color.cleanerDanger) {
                    Label("Includes \(preview.fromLastCleanupCount) items LittleTidy moved here in its last cleanup. Emptying removes your only way to restore them.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(Color.cleanerDangerText)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(preview.items.prefix(12), id: \.rowID) { item in
                        HStack {
                            Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            if item.isFromLastCleanup {
                                Text("last cleanup")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.cleanerDangerText)
                            }
                            Spacer()
                            Text(ByteCountFormatter.cleanerString(from: item.bytes))
                                .foregroundStyle(Color.cleanerSecondaryText)
                                .monospacedDigit()
                        }
                        .font(.callout)
                    }
                    if preview.items.count > 12 {
                        Text("and \(preview.items.count - 12) more")
                            .font(.subheadline)
                            .foregroundStyle(Color.cleanerSecondaryText)
                    }
                }
            }
            .frame(maxHeight: 180)
            Text("Items in use, locked or owned by another account are skipped.")
                .font(.subheadline)
                .foregroundStyle(Color.cleanerSecondaryText)
        }
    }
}

private struct TrashEmptyResultView: View {
    let result: TrashEmptyResult

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let blocked = result.blockedReason {
                Label(blocked, systemImage: "hand.raised").foregroundStyle(Color.cleanerWarningText)
            } else {
                Label("\(result.removed.count) items removed, \(ByteCountFormatter.cleanerString(from: result.bytesRemoved)) freed.",
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.cleanerSuccessText)
                if !result.skipped.isEmpty {
                    Text("\(result.skipped.count) skipped: \(result.skipped.prefix(3).map { $0.url.lastPathComponent }.joined(separator: ", ")).")
                        .font(.callout)
                        .foregroundStyle(Color.cleanerSecondaryText)
                }
                if !result.keptUnlisted.isEmpty {
                    Text("\(result.keptUnlisted.count) kept: moved to the Trash after this list was made.")
                        .font(.callout)
                        .foregroundStyle(Color.cleanerSecondaryText)
                }
                if !result.failed.isEmpty {
                    Text("\(result.failed.count) could not be removed.")
                        .font(.callout)
                        .foregroundStyle(Color.cleanerDangerText)
                }
            }
        }
    }
}

// MARK: - Clean all safe

/// One confirmation for everything LittleTidy classes as safe: what is
/// removed for good, what moves to the Trash, and what is left out and why.
struct CleanAllSafeSheet: View {
    let store: ScanReviewStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.smartCareEmptyTrashAction) private var parentEmptyTrash

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let summary = store.cleanAllSummary {
                CleanupSummaryView(
                    summary: summary,
                    store: store
                )
                .environment(
                    \.smartCareEmptyTrashAction,
                    SmartCareEmptyTrashAction(ownerID: ObjectIdentifier(store)) {
                        parentEmptyTrash()
                        dismiss()
                    }
                )
            } else if store.isCleaningDeveloperStorage {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Cleaning…")
                }
            } else if let plan = store.cleanAllPlan {
                CleanAllConfirmView(plan: plan, store: store)
            }
        }
        .padding(24)
        .frame(width: 600)
    }
}

private struct CleanAllPermanentRow: Identifiable {
    let id: Int
    let text: String
    let count: Int
    let bytes: Int64
}

private struct CleanAllConfirmView: View {
    let plan: SmartCareCleanPlan
    let store: ScanReviewStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let permanent = plan.irreversibleItems
        let permanentBytes = permanent.reduce(Int64(0)) { $0 + $1.bytes }
        let reversible = plan.items.filter { !$0.isIrreversibleCleanup }
        let total = ByteCountFormatter.cleanerString(from: plan.totalBytes)

        VStack(alignment: .leading, spacing: 14) {
            Text("Clean \(total) safely?").font(.title2.weight(.semibold))
            Text("\(plan.itemCount == 1 ? "1 item" : "\(plan.itemCount) items") LittleTidy considers safe to rebuild. Nothing else is touched, and the Trash is not emptied.")
                .font(.callout)
                .foregroundStyle(Color.cleanerSecondaryText)

            if !permanent.isEmpty {
                SmartCarePanel(edge: Color.cleanerDanger, tint: Color.cleanerDanger) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Removed for good", systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundStyle(Color.cleanerDangerText)
                        Text("These cannot be restored.").font(.callout)
                        ForEach(permanentRows(permanent)) { row in
                            HStack {
                                Text(row.text).font(.callout)
                                Spacer()
                                Text(row.count == 1 ? "1 item" : "\(row.count) items")
                                    .foregroundStyle(Color.cleanerSecondaryText)
                                Text(ByteCountFormatter.cleanerString(from: row.bytes)).monospacedDigit()
                                    .frame(minWidth: 64, alignment: .trailing)
                            }
                            .font(.callout)
                        }
                    }
                }
            }

            if !reversible.isEmpty {
                SmartCarePanel {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Moved to the Trash", systemImage: "checkmark.circle.fill")
                            .font(.headline)
                            .foregroundStyle(Color.cleanerSuccessText)
                        Text("These can be restored until you empty the Trash.").font(.callout)
                        ForEach(plan.groups) { group in
                            let members = reversible.filter { SmartCareCleanPlanner.cardID(for: $0) == group.cardID }
                            if !members.isEmpty {
                                HStack {
                                    Text(group.cardID.title)
                                    Spacer()
                                    Text(members.count == 1 ? "1 item" : "\(members.count) items")
                                        .foregroundStyle(Color.cleanerSecondaryText)
                                    Text(ByteCountFormatter.cleanerString(from: members.reduce(Int64(0)) { $0 + $1.bytes }))
                                        .monospacedDigit()
                                        .frame(minWidth: 64, alignment: .trailing)
                                }
                                .font(.callout)
                            }
                        }
                    }
                }
            }

            if !plan.skipped.isEmpty {
                SmartCarePanel {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Left out for now", systemImage: "hand.raised")
                            .font(.headline)
                            .foregroundStyle(Color.cleanerWarningText)
                        Text("Not part of the total above.").font(.callout)
                        ForEach(plan.skipped.prefix(4), id: \.rowID) { item in
                            Text("\(item.name): \(item.reason)")
                                .font(.subheadline)
                                .foregroundStyle(Color.cleanerSecondaryText)
                        }
                        if plan.skipped.count > 4 {
                            Text("and \(plan.skipped.count - 4) more")
                                .font(.subheadline)
                                .foregroundStyle(Color.cleanerSecondaryText)
                        }
                    }
                }
            }

            Text("Safety checks run again for each item. Anything in use is skipped, never forced.")
                .font(.subheadline)
                .foregroundStyle(Color.cleanerSecondaryText)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button {
                    store.confirmCleanAllSafe()
                } label: {
                    HStack(spacing: 6) {
                        if !permanent.isEmpty { Image(systemName: "exclamationmark.triangle.fill") }
                        Text(permanent.isEmpty
                             ? "Clean \(total)"
                             : "Clean \(total) (\(ByteCountFormatter.cleanerString(from: permanentBytes)) permanent)")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(plan.isEmpty)
            }
        }
    }

    private func permanentRows(_ items: [DeveloperStorageItem]) -> [CleanAllPermanentRow] {
        func bucket(_ item: DeveloperStorageItem) -> (Int, String) {
            switch item.cleanupMechanism {
            case .simctl, .xcodeManaged: (0, "Simulators, removed with Apple's simctl")
            case .homebrewCleanup: (1, "Homebrew downloads and old versions, removed with brew")
            case .homebrewAutoremove: (2, "Unused Homebrew dependencies, removed with brew autoremove")
            default: (3, "Items that are downloaded again when needed")
            }
        }
        return Dictionary(grouping: items, by: { bucket($0).0 })
            .map { key, group in
                let text = bucket(group[0]).1
                return CleanAllPermanentRow(id: key, text: text, count: group.count, bytes: group.reduce(0) { $0 + $1.bytes })
            }
            .sorted { $0.bytes > $1.bytes }
    }
}

// MARK: - Result

/// The summary after a cleanup: what is free now, what waits in the Trash,
/// what a snapshot still holds, what was not removed and why, and how to undo.
struct CleanupSummaryView: View {
    let summary: CleanupSummary
    let store: ScanReviewStore
    /// Only the developer cleanup has a Developer Storage screen to open.
    var showsDeveloperLink = true

    private var title: String {
        if summary.removedCount == 0 { return "Nothing was cleaned" }
        return summary.hasProblems ? "Cleanup finished with problems" : "Cleanup finished"
    }

    private var titleSymbol: (String, Color) {
        if summary.removedCount == 0 { return ("exclamationmark.triangle.fill", Color.cleanerDanger) }
        return summary.hasProblems ? ("exclamationmark.triangle.fill", Color.cleanerWarning) : ("checkmark.circle.fill", Color.cleanerSuccess)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: titleSymbol.0).foregroundStyle(titleSymbol.1).font(.title2).accessibilityHidden(true)
                Text(title).font(.title2.weight(.semibold))
            }
            if summary.hasProblems, summary.removedCount > 0 {
                Text("\(summary.removedCount) done. \(summary.failed.count) failed, \(summary.skipped.count) skipped.")
                    .font(.callout)
                    .foregroundStyle(Color.cleanerSecondaryText)
            }

            if summary.removedCount > 0 {
                CleanupSummaryPanels(
                    freedNowBytes: summary.freedNowBytes,
                    inTrashBytes: summary.inTrashBytes,
                    restorableCount: summary.restorable.count,
                    heldBySnapshotBytes: summary.heldBySnapshotBytes,
                    store: store
                )
                if !summary.lines.isEmpty {
                    CleanupSummaryCardLines(lines: summary.lines)
                }
            }
            if !summary.skipped.isEmpty {
                CleanupSummaryProblemPanel(
                    title: "Skipped",
                    items: summary.skipped,
                    symbol: "hand.raised",
                    tint: Color.cleanerWarningText,
                    footnote: "Nothing was changed for these."
                )
            }
            if !summary.failed.isEmpty {
                CleanupSummaryProblemPanel(
                    title: "Failed",
                    items: summary.failed,
                    symbol: "exclamationmark.triangle.fill",
                    tint: Color.cleanerDangerText,
                    footnote: nil
                )
            }
            CleanupSummaryRestoreSection(
                restoreResult: store.restoreResult,
                irreversibleCount: summary.irreversibleCount
            )
            CleanupSummaryActions(
                showsDeveloperLink: showsDeveloperLink,
                store: store
            )
        }
    }
}

private struct CleanupSummaryPanels: View {
    let freedNowBytes: Int64
    let inTrashBytes: Int64
    let restorableCount: Int
    let heldBySnapshotBytes: Int64?
    let store: ScanReviewStore

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            CleanupSummaryNumberPanel(
                symbol: "checkmark.circle.fill",
                tint: Color.cleanerSuccess,
                textTint: Color.cleanerSuccessText,
                title: "Freed now",
                bytes: freedNowBytes,
                text: "Removed for good and available on your disk now."
            )
            if inTrashBytes > 0 {
                CleanupSummaryNumberPanel(
                    symbol: "trash",
                    tint: Color(nsColor: .systemGray),
                    textTint: Color.cleanerSecondaryText,
                    title: "In the Trash",
                    bytes: inTrashBytes,
                    text: "Moved, not freed yet. The space comes back when you empty the Trash."
                ) {
                    CleanupSummaryInTrashActions(
                        restorableCount: restorableCount,
                        hasRestoreResult: store.restoreResult != nil,
                        isRestoring: store.isRestoring,
                        store: store
                    )
                }
            }
            if let held = heldBySnapshotBytes {
                CleanupSummaryNumberPanel(
                    symbol: "clock.arrow.circlepath",
                    tint: Color.cleanerWarning,
                    textTint: Color.cleanerWarningText,
                    title: "Held by a snapshot",
                    bytes: held,
                    text: "Time Machine still keeps a copy of these removed files. macOS releases it when it needs the space."
                )
            }
        }
    }
}

private struct CleanupSummaryNumberPanel<Actions: View>: View {
    let symbol: String
    let tint: Color
    let textTint: Color
    let title: String
    let bytes: Int64
    let text: String
    @ViewBuilder let actions: Actions

    init(
        symbol: String,
        tint: Color,
        textTint: Color,
        title: String,
        bytes: Int64,
        text: String,
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.symbol = symbol
        self.tint = tint
        self.textTint = textTint
        self.title = title
        self.bytes = bytes
        self.text = text
        self.actions = actions()
    }

    var body: some View {
        SmartCarePanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    SmartCareTile(symbol: symbol, tint: textTint, fill: tint.opacity(0.18), size: 28)
                    Text(title).font(.callout.weight(.medium))
                }
                SmartCareNumber(bytes: bytes, size: 26)
                Text(text).font(.subheadline).foregroundStyle(Color.cleanerSecondaryText)
                actions
            }
        }
    }
}

private struct CleanupSummaryInTrashActions: View {
    let restorableCount: Int
    let hasRestoreResult: Bool
    let isRestoring: Bool
    let store: ScanReviewStore
    @Environment(\.smartCareEmptyTrashAction) private var emptyTrash

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if restorableCount > 0, !hasRestoreResult {
                Button {
                    store.restoreLastCleanup()
                } label: {
                    Label(restorableCount == 1 ? "Restore" : "Restore All", systemImage: "arrow.uturn.backward")
                }
                .disabled(isRestoring)
            }
            Button("Open Trash") { store.openTrash() }
            Divider()
            Button(role: .destructive) {
                emptyTrash()
            } label: {
                Label("Empty Trash…", systemImage: "trash").foregroundStyle(Color.cleanerDangerText)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }
}

private struct CleanupSummaryCardLines: View {
    let lines: [CleanupSummary.CardLine]

    var body: some View {
        SmartCarePanel {
            VStack(spacing: 0) {
                ForEach(lines) { line in
                    HStack {
                        Text(line.cardID.title)
                        Spacer()
                        Text(line.removedCount == 1 ? "1 item" : "\(line.removedCount) items")
                            .foregroundStyle(Color.cleanerSecondaryText)
                        Text(ByteCountFormatter.cleanerString(from: line.bytes))
                            .monospacedDigit()
                            .frame(minWidth: 70, alignment: .trailing)
                    }
                    .font(.callout)
                    .padding(.vertical, 6)
                    if line.id != lines.last?.id { Divider() }
                }
            }
        }
    }
}

private struct CleanupSummaryProblemPanel: View {
    let title: String
    let items: [CleanupSummary.Problem]
    let symbol: String
    let tint: Color
    let footnote: String?

    var body: some View {
        SmartCarePanel {
            VStack(alignment: .leading, spacing: 6) {
                Label("\(items.count) \(title.lowercased())", systemImage: symbol)
                    .font(.headline)
                    .foregroundStyle(tint)
                ForEach(items.prefix(4), id: \.rowID) { item in
                    Text("\(item.name): \(item.reason)")
                        .font(.subheadline)
                        .foregroundStyle(Color.cleanerSecondaryText)
                        .lineLimit(2)
                }
                if items.count > 4 {
                    Text("and \(items.count - 4) more").font(.subheadline).foregroundStyle(Color.cleanerSecondaryText)
                }
                if let footnote {
                    Text(footnote).font(.subheadline).foregroundStyle(Color.cleanerSecondaryText)
                }
            }
        }
    }
}

private struct CleanupSummaryRestoreSection: View {
    let restoreResult: TrashRestoreResult?
    let irreversibleCount: Int

    var body: some View {
        if let restore = restoreResult {
            VStack(alignment: .leading, spacing: 3) {
                Label(restore.restored.count == 1 ? "1 item put back." : "\(restore.restored.count) items put back.",
                      systemImage: "arrow.uturn.backward.circle")
                    .foregroundStyle(Color.cleanerSuccessText)
                ForEach(Array(restore.notRestored.prefix(4)), id: \.rowID) { issue in
                    Text("\(issue.name): \(issue.reason)")
                        .font(.subheadline)
                        .foregroundStyle(Color.cleanerSecondaryText)
                }
            }
        } else if irreversibleCount > 0 {
            Text(irreversibleCount == 1
                 ? "1 removed item cannot be restored. It was removed through its own tool, not moved to the Trash."
                 : "\(irreversibleCount) removed items cannot be restored. They were removed through their own tools, not moved to the Trash.")
                .font(.subheadline)
                .foregroundStyle(Color.cleanerSecondaryText)
        }
    }
}

private struct CleanupSummaryActions: View {
    let showsDeveloperLink: Bool
    let store: ScanReviewStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack {
            Spacer()
            if showsDeveloperLink {
                Button("Open Developer Storage") {
                    dismiss()
                    store.selectedSection = .developerStorage
                }
            }
            Button("Done") {
                if !showsDeveloperLink {
                    store.dismissEverydayReview()
                }
                dismiss()
            }.keyboardShortcut(.defaultAction)
        }
        .controlSize(.small)
    }
}
