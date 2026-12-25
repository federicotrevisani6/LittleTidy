import LittleTidyCore
import SwiftUI

struct CleanupPlanView: View {
    let store: ScanReviewStore
    @State private var showingCleanupConfirmation = false
    @State private var checkedValidation: CleanupPlanValidation?

    private static let checking = CleanupPlanValidation(
        state: .checking,
        title: "Checking the plan",
        detail: "Looking at the selected files.",
        warnings: []
    )

    var body: some View {
        let request = store.cleanupPlanRequest
        // While a new check runs, the last answer stays on screen. The button
        // checks the plan again before anything is removed.
        let validation = request.immediateValidation ?? checkedValidation ?? Self.checking

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                CleanupPlanSummaryPanel(
                    store: store,
                    validation: validation,
                    showingCleanupConfirmation: $showingCleanupConfirmation
                )
                .sheet(isPresented: $showingCleanupConfirmation) {
                    CleanupConfirmationSheet(
                        store: store,
                        message: cleanupConfirmationMessage
                    )
                    .frame(minWidth: 520)
                    .padding(22)
                }

                if let cleanupErrorMessage = store.cleanupErrorMessage {
                    Label(cleanupErrorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.cleanerWarning)
                        .padding(12)
                        .cleanerSubtleSurface()
                }

                if let cleanupResultMessage = store.cleanupResultMessage {
                    Label(cleanupResultMessage, systemImage: "checkmark.circle")
                        .foregroundStyle(Color.cleanerSuccess)
                        .padding(12)
                        .cleanerSubtleSurface()
                }

                CleanupReportView(store: store)

                CleanupCategoryGroupsView(store: store)

                CleanupHistoryView(store: store)
            }
            .padding(24)
        }
        .task(id: request) {
            if let result = await request.validate(), !Task.isCancelled {
                checkedValidation = result
            }
        }
    }

    private var cleanupConfirmationMessage: String {
        let isPermanent = store.deletionMode.isPermanent
        var lines = [
            isPermanent
                ? "\(counted(store.selectedFilesystemEntryCount, "file or folder", plural: "files & folders")) (\(ByteCountFormatter.cleanerString(from: store.selectedBytes))) will be PERMANENTLY deleted, skipping Trash."
                : "\(counted(store.selectedFilesystemEntryCount, "file or folder", plural: "files & folders")) (\(ByteCountFormatter.cleanerString(from: store.selectedBytes))) will be moved to Trash.",
            isPermanent
                ? "WARNING: This operation is permanent and cannot be undone."
                : "This does not permanently delete them.",
            "System folders are excluded."
        ]

        let breakdown = store.selectedCategoryBreakdown
        if !breakdown.isEmpty {
            lines.append("")
            lines.append(contentsOf: breakdown.map { category, count, bytes in
                "\(category.displayTitle): \(counted(count, "item")), \(ByteCountFormatter.cleanerString(from: bytes))"
            })
        }

        let riskBreakdown = store.selectedRiskBreakdown
        if !riskBreakdown.isEmpty {
            lines.append("")
            lines.append(contentsOf: riskBreakdown.map { risk, count, bytes in
                "\(risk.title): \(counted(count, "item")), \(ByteCountFormatter.cleanerString(from: bytes))"
            })
        }

        return lines.joined(separator: "\n")
    }
}

private struct CleanupConfirmationSheet: View {
    @Bindable var store: ScanReviewStore
    let message: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let isPermanent = store.deletionMode.isPermanent

        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isPermanent ? "exclamationmark.triangle.fill" : "trash")
                    .font(.title2)
                    .foregroundStyle(isPermanent ? Color.cleanerDanger : Color.cleanerWarning)
                VStack(alignment: .leading, spacing: 4) {
                    Text(isPermanent ? "Permanently Delete Selected Items?" : "Move Selected Items to Trash?")
                        .font(.title2.weight(.semibold))
                    Text(isPermanent ? "Files will be erased immediately, skipping the Trash. This cannot be undone." : "LittleTidy moves files to Trash. You can still recover them from Finder.")
                        .foregroundStyle(.secondary)
                }
            }

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(12)
                .cleanerSubtleSurface()

            CleanupBreakdownPanel(store: store)

            if store.selectedNeedsManualReview {
                Toggle(isOn: $store.manualReviewConfirmed) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("I manually reviewed the non-high-confidence items")
                            .font(.subheadline.weight(.semibold))
                        Text("Medium and low confidence items are never selected by bulk actions, so confirm that you inspected them before cleanup.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button(role: .destructive) {
                    dismiss()
                    store.executeCleanup()
                } label: {
                    Label(
                        isPermanent ? "Permanently Delete" : "Move to Trash",
                        systemImage: isPermanent ? "flame.fill" : "trash"
                    )
                }
                .disabled(store.selectedNeedsManualReview && !store.manualReviewConfirmed)
                .buttonStyle(.borderedProminent)
            }
        }
    }
}

private struct CleanupBreakdownPanel: View {
    let store: ScanReviewStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Plan Breakdown", systemImage: "list.bullet.rectangle")
                .font(.headline)

            ForEach(store.selectedCategoryBreakdown, id: \.0) { category, count, bytes in
                HStack {
                    Text(category.displayTitle)
                    Spacer()
                    Text("\(counted(count, "item"))")
                        .foregroundStyle(.secondary)
                    Text(ByteCountFormatter.cleanerString(from: bytes))
                        .monospacedDigit()
                }
                .font(.caption)
            }

            Divider()

            ForEach(store.selectedRiskBreakdown, id: \.0) { risk, count, bytes in
                HStack {
                    Text(risk.title)
                    Spacer()
                    Text("\(counted(count, "item"))")
                        .foregroundStyle(.secondary)
                    Text(ByteCountFormatter.cleanerString(from: bytes))
                        .monospacedDigit()
                }
                .font(.caption)
            }

            Label(store.includeRelatedAppData ? "Matched related app data is included." : "Related app data is excluded unless deep uninstall is enabled.", systemImage: "folder.badge.gearshape")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .cleanerSubtleSurface()
    }
}

private struct CleanupPlanSummaryPanel: View {
    let store: ScanReviewStore
    let validation: CleanupPlanValidation
    @Binding var showingCleanupConfirmation: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        store.selectedSection = .smartCare
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                            .font(.subheadline)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)

                    Text("Cleanup Plan")
                        .font(.largeTitle.weight(.semibold))
                    Text(store.deletionMode.isPermanent ? "Final review. These items will be erased, not moved to the Trash." : "Final review before moving anything to Trash.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    if store.validateCleanupPlan() != nil {
                        store.manualReviewConfirmed = !store.selectedNeedsManualReview
                        showingCleanupConfirmation = true
                    }
                } label: {
                    Label(
                        store.isCleaning ? "Cleaning" : (store.deletionMode.isPermanent ? "Permanently Delete Selected" : "Move Selected to Trash"),
                        systemImage: store.deletionMode.isPermanent ? "flame.fill" : "trash"
                    )
                }
                .disabled(!validation.canMoveToTrash)
                .buttonStyle(.borderedProminent)
                .accessibilityHint("Opens the final confirmation before removing selected items.")
            }

            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("\(counted(store.selectedItems.count, "item")) selected", systemImage: "checkmark.circle")
                    Label("\(counted(store.selectedFilesystemEntryCount, "file or folder", plural: "files & folders")) planned", systemImage: "doc.badge.gearshape")
                    Label(ByteCountFormatter.cleanerString(from: store.selectedBytes), systemImage: "externaldrive.badge.minus")
                    Label(appSupportDataSummary, systemImage: "lock.shield")
                        .foregroundStyle(.secondary)
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    Label(validation.title, systemImage: iconName)
                        .font(.headline)
                        .foregroundStyle(iconColor)

                    Text(validation.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    ForEach(validation.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(18)
        .cleanerSurface()
    }

    private var iconName: String {
        switch validation.state {
        case .checking, .noSelection:
            return "checkmark.circle"
        case .ready:
            return "checkmark.seal"
        case .blocked:
            return "xmark.octagon"
        }
    }

    private var iconColor: Color {
        switch validation.state {
        case .checking, .noSelection:
            return .secondary
        case .ready:
            return .cleanerSuccess
        case .blocked:
            return .cleanerWarning
        }
    }

    private var appSupportDataSummary: String {
        if store.selectedItems.contains(where: { $0.category == .unusedApp }) {
            return store.includeRelatedAppData ? "Matched app support data is included." : "Matched app support data is excluded."
        }
        return "System folders are excluded."
    }
}

private struct CleanupCategoryGroupsView: View {
    let store: ScanReviewStore

    private var items: [ReviewItem] {
        store.selectedItems
    }

    private var introText: String {
        if items.isEmpty { return "Choose a category and select the items you want LittleTidy to handle." }
        return store.deletionMode.isPermanent
            ? "Everything below is erased for good. Remove anything you want to keep."
            : "Everything below moves to the Trash. Remove anything you want to keep."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(items.isEmpty ? "Build a Cleanup Plan" : "Selected Items")
                    .font(.title2.weight(.semibold))
                Text(introText)
                    .foregroundStyle(.secondary)
            }

            if items.isEmpty {
                HStack(spacing: 12) {
                    PlanCategoryButton(
                        title: "Caches",
                        systemImage: "shippingbox",
                        targetSection: .caches,
                        store: store
                    )
                    PlanCategoryButton(
                        title: "Duplicates",
                        systemImage: "doc.on.doc",
                        targetSection: .duplicates,
                        store: store
                    )
                    PlanCategoryButton(
                        title: "Large Files",
                        systemImage: "internaldrive",
                        targetSection: .largeFiles,
                        store: store
                    )
                    PlanCategoryButton(
                        title: "Applications",
                        systemImage: "app.badge",
                        targetSection: .unusedApps,
                        store: store
                    )
                }
            } else {
                ForEach(categoryGroups, id: \.category) { group in
                    CleanupCategoryGroupSection(group: group, store: store)
                }
            }
        }
    }

    private var categoryGroups: [CleanupCategoryGroup] {
        CleanupCategoryGroup.orderedCategories.compactMap { category in
            let categoryItems = items.filter { $0.category == category }
            guard !categoryItems.isEmpty else {
                return nil
            }
            return CleanupCategoryGroup(category: category, items: categoryItems)
        }
    }
}

private struct CleanupCategoryGroupSection: View {
    let group: CleanupCategoryGroup
    let store: ScanReviewStore

    var body: some View {
        let groupItems = store.sortedItems(group.items)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(group.title)
                    .font(.headline)
                Spacer()
                Text("\(group.items.count) · \(ByteCountFormatter.cleanerString(from: store.selectedBytes(for: group.category)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 0) {
                ForEach(groupItems) { item in
                    PlanItemRow(item: item, store: store)
                    if item.id != groupItems.last?.id {
                        Divider()
                    }
                }
            }
            .cleanerSurface()
        }
    }
}

private struct PlanCategoryButton: View {
    let title: String
    let systemImage: String
    let targetSection: SidebarSection
    let store: ScanReviewStore

    var body: some View {
        Button {
            store.selectedSection = targetSection
        } label: {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .cleanerInteractiveSurface()
    }
}

/// Compact, read-only row used in the cleanup plan. Unlike the review list it
/// only shows what will be removed plus a single "Remove" affordance.
private struct PlanItemRow: View {
    let item: ReviewItem
    let store: ScanReviewStore

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: ReviewRisk.risk(for: item.confidence).systemImage)
                .foregroundStyle(riskColor)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.location)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .layoutPriority(1)

            Spacer()

            Text(ByteCountFormatter.cleanerString(from: store.selectedBytes(for: item)))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Button {
                store.revealInFinder(item)
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Reveal in Finder")

            Button {
                store.toggleSelection(for: item)
            } label: {
                Label("Remove", systemImage: "minus.circle")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Remove from cleanup plan")
            .accessibilityLabel("Remove \(item.title) from cleanup plan")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var riskColor: Color {
        switch ReviewRisk.risk(for: item.confidence) {
        case .low: .cleanerSuccess
        case .review: .cleanerWarning
        case .careful: .cleanerDanger
        }
    }
}

private struct CleanupCategoryGroup {
    static let orderedCategories: [CleanupCategory] = [.duplicate, .largeFile, .unusedApp, .cache]

    let category: CleanupCategory
    let items: [ReviewItem]

    var title: String {
        switch category {
        case .duplicate:
            return "Duplicates"
        case .largeFile:
            return "Large Files"
        case .unusedApp:
            return "Unused Apps"
        case .cache:
            return "Caches"
        }
    }

}

private struct CleanupHistoryView: View {
    let store: ScanReviewStore

    private var totalFreed: Int64 {
        store.cleanupHistory.reduce(Int64(0)) { $0 + $1.bytesFreed }
    }

    var body: some View {
        if !store.cleanupHistory.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(store.cleanupHistory.prefix(10)) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Image(systemName: "clock.arrow.circlepath")
                                .foregroundStyle(.secondary)
                                .frame(width: 18)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.subheadline.weight(.medium))
                                Text(historyDetail(for: entry))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Text(ByteCountFormatter.cleanerString(from: entry.bytesFreed))
                                .font(.headline)
                                .foregroundStyle(Color.cleanerSuccess)
                        }
                    }

                    if store.cleanupHistory.count > 10 {
                        Text("\(store.cleanupHistory.count - 10) earlier cleanups not shown")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button("Clear History", role: .destructive) {
                        store.clearCleanupHistory()
                    }
                    .controlSize(.small)
                    .padding(.top, 4)
                }
                .padding(.top, 8)
            } label: {
                HStack {
                    Label("Cleanup History", systemImage: "clock.arrow.circlepath")
                        .font(.headline)
                    Spacer()
                    Text("\(ByteCountFormatter.cleanerString(from: totalFreed)) freed total")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
            .cleanerSurface()
        }
    }

    private func historyDetail(for entry: CleanupHistoryEntry) -> String {
        var parts = ["\(entry.movedCount) removed"]
        if entry.skippedCount > 0 {
            parts.append("\(entry.skippedCount) skipped")
        }
        if entry.failedCount > 0 {
            parts.append("\(entry.failedCount) failed")
        }
        return parts.joined(separator: " · ")
    }
}

private struct CleanupReportView: View {
    @Bindable var store: ScanReviewStore

    private var items: [CleanupReportItem] {
        store.filteredCleanupReportItems()
    }

    private var failedCount: Int {
        items.count { $0.status == .failed }
    }

    var body: some View {
        let currentItems = items
        if !store.cleanupReportItems.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Cleanup Report", systemImage: "list.bullet.clipboard")
                        .font(.headline)
                    Spacer()
                    Picker("Report Filter", selection: $store.cleanupReportFilter) {
                        ForEach(CleanupReportFilter.allCases) { filter in
                            Text(filter.title).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 280)
                    Button {
                        store.startOrCancelScan()
                    } label: {
                        Label("Rescan", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(store.isScanning)
                    if store.cleanupReportItems.contains(where: { $0.destinationURL != nil }) {
                        Button {
                            store.openTrash()
                        } label: {
                            Label("Open Trash", systemImage: "trash")
                        }
                    }
                    if failedCount > 0 {
                        Button {
                            store.retryFailedCleanup()
                        } label: {
                            Label("Retry Failed", systemImage: "arrow.clockwise")
                        }
                    }
                }

                if currentItems.isEmpty {
                    ContentUnavailableView(
                        "No Report Items",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text("Choose another report filter to see cleanup entries.")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(18)
                } else {
                    ForEach(currentItems) { item in
                        CleanupReportRow(
                            status: item.status,
                            category: item.category,
                            bytes: item.bytes,
                            sourceURL: item.sourceURL,
                            destinationURL: item.destinationURL,
                            reason: item.reason,
                            message: item.message,
                            store: store
                        )
                    }
                }
            }
            .padding(16)
            .cleanerSurface()
        }
    }
}

private struct CleanupReportRow: View {
    let status: CleanupReportItem.Status
    let category: CleanupCategory?
    let bytes: Int64
    let sourceURL: URL
    let destinationURL: URL?
    let reason: String
    let message: String
    let store: ScanReviewStore

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: iconName)
                .foregroundStyle(iconColor)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(status.rawValue)
                        .font(.subheadline.weight(.semibold))
                    if let category {
                        Text(category.rawValue)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(ByteCountFormatter.cleanerString(from: bytes))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text(sourceURL.path(percentEncoded: false))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let destinationURL {
                    Text(destinationURL.path(percentEncoded: false))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Text(reason)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                if status == .skipped || status.isStillThere {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(status.isStillThere ? Color.cleanerWarning : Color.secondary)
                        .lineLimit(2)
                }
            }

            VStack(alignment: .trailing, spacing: 6) {
                if let destinationURL {
                    Button {
                        store.revealInFinder(forURL: destinationURL)
                    } label: {
                        Label("Reveal in Trash", systemImage: "magnifyingglass")
                    }
                } else if status != .deleted {
                    Button {
                        store.revealInFinder(forURL: sourceURL)
                    } label: {
                        Label(status.isStillThere ? "Reveal Source" : "Reveal", systemImage: "magnifyingglass")
                    }
                }
            }
            .controlSize(.small)
        }
    }

    private var iconName: String {
        switch status {
        case .moved, .deleted:
            return "checkmark.circle"
        case .skipped:
            return "minus.circle"
        case .cameBack, .failed:
            return "exclamationmark.triangle"
        }
    }

    private var iconColor: Color {
        switch status {
        case .moved, .deleted:
            return .cleanerSuccess
        case .skipped:
            return .secondary
        case .cameBack, .failed:
            return .cleanerWarning
        }
    }
}
