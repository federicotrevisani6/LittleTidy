import AppKit
import LittleTidyCore
import SwiftUI

struct ReviewListView: View {
    enum HeaderStyle {
        case large
        case section
    }

    let title: String
    let subtitle: String
    var category: CleanupCategory?
    let store: ScanReviewStore
    var headerStyle: HeaderStyle = .large
    @State private var showingCacheSelectionConfirmation = false

    private var baseItems: [ReviewItem] {
        if let category {
            return store.items(for: category)
        }
        return store.items
    }

    var body: some View {
        // Filtered and sorted once here, then shared by the parts below.
        let visibleItems = filteredItems

        VStack(alignment: .leading, spacing: 0) {
            if headerStyle == .large {
                VStack(alignment: .leading, spacing: 10) {
                    CleanerPageHeader(title, subtitle: subtitle) {
                        SortPicker(store: store)
                    }

                    ReviewBatchToolbar(
                        store: store,
                        category: category,
                        visibleItems: visibleItems,
                        showingCacheSelectionConfirmation: $showingCacheSelectionConfirmation
                    )

                    if category == .largeFile {
                        HStack(spacing: 8) {
                            Text("Minimum size:")
                                .font(.caption)
                                .foregroundStyle(Color.cleanerSecondaryText)
                            ForEach([100_000_000, 250_000_000, 500_000_000, 1_000_000_000] as [Int64], id: \.self) { size in
                                LargeFileThresholdButton(size: size, store: store)
                            }
                            Spacer()
                            Text("Scanning: \(store.scanRoots.map(\.lastPathComponent).joined(separator: ", "))")
                                .font(.caption)
                                .foregroundStyle(Color.cleanerSecondaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }

                    if category == .duplicate {
                        HStack(spacing: 8) {
                            Text("Min duplicate size: \(ByteCountFormatter.cleanerString(from: store.minimumDuplicateSize))")
                                .font(.caption)
                                .foregroundStyle(Color.cleanerSecondaryText)
                            Spacer()
                            Text("Scanning: \(store.scanRoots.map(\.lastPathComponent).joined(separator: ", "))")
                                .font(.caption)
                                .foregroundStyle(Color.cleanerSecondaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 12)

                Divider()
            }

            ReviewListContent(
                category: category,
                headerStyle: headerStyle,
                items: visibleItems,
                store: store
            )
        }
        .task(id: category) {
            if category != .unusedApp, store.reviewFilterScope == .includesRelatedData {
                store.reviewFilterScope = .all
            }
            if category == .unusedApp {
                await store.refreshApplicationsIfNeededAsync()
            }
        }
        .confirmationDialog(
            "Select reviewed caches?",
            isPresented: $showingCacheSelectionConfirmation,
            titleVisibility: .visible
        ) {
            let visibleCacheItems = visibleItems.filter { $0.category == .cache }
            Button("Select \(visibleCacheItems.count) Visible Cache Items") {
                store.selectVisibleReviewedItems(visibleCacheItems, includeCaches: true)
            }
            .disabled(visibleCacheItems.isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            let visibleCacheItems = visibleItems.filter { $0.category == .cache }
            let bytes = visibleCacheItems.reduce(Int64(0)) { $0 + $1.bytes }
            Text("\(visibleCacheItems.count) visible cache items, \(ByteCountFormatter.cleanerString(from: bytes)) will be selected. Nothing is removed until you confirm the Cleanup Plan.")
        }
    }

    private var filteredItems: [ReviewItem] {
        guard headerStyle == .large else {
            return baseItems
        }
        return store.visibleReviewItems(from: baseItems)
    }
}

private struct LargeFileThresholdButton: View {
    let size: Int64
    let store: ScanReviewStore

    var body: some View {
        Button(ByteCountFormatter.cleanerString(from: size)) {
            store.largeFileThreshold = size
            if store.hasCompletedScan && !store.isScanning {
                store.startOrCancelScan()
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .tint(store.largeFileThreshold == size ? Color.accentColor : nil)
    }
}

private struct ReviewListContent: View {
    let category: CleanupCategory?
    let headerStyle: ReviewListView.HeaderStyle
    let items: [ReviewItem]
    let store: ScanReviewStore

    private var hasActiveFilter: Bool {
        headerStyle == .large && (store.reviewFilterScope != .all || !store.reviewSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var emptyTitle: String {
        hasActiveFilter ? "No Matching Items" : "No Items Found"
    }

    private var emptyDescription: String {
        hasActiveFilter ? "Adjust search or filter scope to show more results." : "Run a scan or choose another category."
    }

    var body: some View {
        let activeFilter = hasActiveFilter
        let isLoading = (store.isScanning && items.isEmpty) || (category == .unusedApp && store.isLoadingApplications && items.isEmpty)
        let showEmpty = !isLoading && items.isEmpty

        if isLoading {
            VStack(spacing: 12) {
                ProgressView(category == .unusedApp && store.isLoadingApplications ? "Scanning installed applications…" : "\(store.scanPhase)…")
                if store.isScanning {
                    if let loc = store.currentScanLocation {
                        Text(loc)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text("\(store.scannedFiles.formatted()) files indexed · \(ByteCountFormatter.cleanerString(from: store.scannedBytes))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else {
            List {
                ForEach(items) { item in
                    ReviewExpandableRow(item: item, store: store)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .overlay {
                ContentUnavailableView {
                    Label(emptyTitle, systemImage: activeFilter ? "line.3.horizontal.decrease.circle" : "magnifyingglass")
                } description: {
                    Text(emptyDescription)
                } actions: {
                    ReviewListEmptyActions(category: category, store: store)
                        .opacity(activeFilter ? 0 : 1)
                        .allowsHitTesting(!activeFilter)
                        .accessibilityHidden(activeFilter)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
                .opacity(showEmpty ? 1 : 0)
                .allowsHitTesting(showEmpty)
                .accessibilityHidden(!showEmpty)
            }
        }
    }
}

private struct ReviewListEmptyActions: View {
    let category: CleanupCategory?
    let store: ScanReviewStore

    var body: some View {
        if category == .unusedApp {
            Button("Scan Applications") {
                store.refreshApplicationsIfNeeded(force: true)
            }
            .buttonStyle(.borderedProminent)
        } else {
            Button(store.hasCompletedScan ? "Rescan Folders" : "Scan Folders Now") {
                store.startOrCancelScan()
            }
            .buttonStyle(.borderedProminent)
            Button("Add Folders…") {
                store.chooseFolders()
            }
            .buttonStyle(.bordered)
        }
    }
}

private struct ReviewExpandableRow: View {
    let item: ReviewItem
    let store: ScanReviewStore
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ReviewRow(
                item: item,
                store: store,
                isExpanded: $isExpanded
            )

            if isExpanded {
                ReviewRowDetail(item: item, store: store)
                    .padding(.leading, 32)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
            }
        }
    }
}

private struct SortPicker: View {
    @Bindable var store: ScanReviewStore

    var body: some View {
        HStack(spacing: 6) {
            Text("Sort")
                .font(.caption)
                .foregroundStyle(Color.cleanerSecondaryText)
            Picker("Sort", selection: $store.reviewSortOption) {
                ForEach(ReviewSortOption.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .fixedSize()
        }
    }
}

private struct ReviewBatchToolbar: View {
    let store: ScanReviewStore
    let category: CleanupCategory?
    let visibleItems: [ReviewItem]
    @Binding var showingCacheSelectionConfirmation: Bool

    private var visibleSafeCount: Int {
        visibleItems.count { $0.confidence == .high && $0.category != .cache }
    }

    private var visibleCacheCount: Int {
        visibleItems.count { $0.category == .cache && $0.confidence == .high }
    }

    private var canSelectSafe: Bool {
        category == .cache ? visibleCacheCount > 0 : visibleSafeCount > 0
    }

    var body: some View {
        HStack(spacing: 12) {
            ReviewFilterPicker(store: store, category: category)
                .fixedSize()

            ReviewBatchSummary(items: visibleItems, store: store)
                .lineLimit(1)

            Spacer(minLength: 8)

            ReviewBatchActions(
                store: store,
                category: category,
                visibleItems: visibleItems,
                canSelectSafe: canSelectSafe,
                showingCacheSelectionConfirmation: $showingCacheSelectionConfirmation
            )
            .fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .controlSize(.small)
    }
}

private struct ReviewFilterPicker: View {
    @Bindable var store: ScanReviewStore
    let category: CleanupCategory?

    private var scopes: [ReviewFilterScope] {
        ReviewFilterScope.allCases.filter { scope in
            if scope == .includesRelatedData { return category == .unusedApp || category == nil }
            return true
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Text("Show")
                .font(.caption)
                .foregroundStyle(Color.cleanerSecondaryText)
            Picker("Show", selection: $store.reviewFilterScope) {
                ForEach(scopes) { scope in
                    Text(scope.title).tag(scope)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
    }
}

private struct ReviewBatchActions: View {
    let store: ScanReviewStore
    let category: CleanupCategory?
    let visibleItems: [ReviewItem]
    let canSelectSafe: Bool
    @Binding var showingCacheSelectionConfirmation: Bool

    private var hasSelectedVisible: Bool {
        store.selectedCount(in: visibleItems) > 0
    }

    var body: some View {
        HStack(spacing: 8) {
            if category == .duplicate {
                Menu {
                    ForEach(DuplicateKeepStrategy.allCases, id: \.self) { strategy in
                        Button {
                            store.applyDuplicateKeepStrategy(strategy)
                        } label: {
                            HStack {
                                Text(strategy.title)
                                if store.duplicateKeepStrategy == strategy {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label(store.duplicateKeepStrategy.title, systemImage: "arrow.triangle.branch")
                }
            }

            Button {
                if category == .cache {
                    showingCacheSelectionConfirmation = true
                } else {
                    store.selectHighConfidence(in: visibleItems)
                }
            } label: {
                Label(category == .cache ? "Select Caches" : "Select Safe", systemImage: "checkmark.circle")
            }
            .disabled(!canSelectSafe)
            .help(category == .cache ? "Review and select all visible cache groups." : "Selects the high-confidence items shown here.")

            Button("Deselect All") {
                store.deselectVisibleItems(visibleItems)
            }
            .disabled(!hasSelectedVisible)

            if store.bulkSelectionUndoMessage != nil {
                Button {
                    store.undoBulkSelection()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
            }
        }
    }
}

private struct ReviewBatchSummary: View {
    let items: [ReviewItem]
    let store: ScanReviewStore

    var body: some View {
        let selected = store.selectedCount(in: items)
        let summaryText = selected > 0
            ? "\(counted(items.count, "item")) · \(selected.formatted()) selected (\(ByteCountFormatter.cleanerString(from: store.selectedBytes(in: items))))"
            : counted(items.count, "item")
        Text(summaryText)
            .font(.caption)
            .foregroundStyle(Color.cleanerSecondaryText)
            .monospacedDigit()
    }
}

private struct ReviewRow: View {
    let item: ReviewItem
    @Bindable var store: ScanReviewStore
    @Binding var isExpanded: Bool

    var body: some View {
        HStack(spacing: 12) {
            Toggle("Select \(item.title)", isOn: $store[reviewItemSelected: item.id])
                .labelsHidden()
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .help(item.isSelected ? "Remove from cleanup plan" : "Add to cleanup plan")

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(item.title)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        SafetyChip(risk: ReviewRisk.risk(for: item.confidence))
                    }

                    Text(item.location)
                        .font(.caption)
                        .foregroundStyle(Color.cleanerSecondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .layoutPriority(1)

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(ByteCountFormatter.cleanerString(from: item.bytes))
                        .font(.body.monospacedDigit())
                        .fixedSize()

                    if !item.detail.isEmpty && item.detail != item.title {
                        Text(item.detail)
                            .font(.caption2)
                            .foregroundStyle(Color.cleanerSecondaryText)
                            .lineLimit(1)
                    }
                }
                .frame(minWidth: 100, alignment: .trailing)

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                isExpanded.toggle()
            }
            .accessibilityHint(isExpanded ? "Collapse details" : "Expand details")
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button {
                store.preview(item)
            } label: {
                Label("Quick Look", systemImage: "eye")
            }
            Button {
                store.revealInFinder(item)
            } label: {
                Label("Reveal in Finder", systemImage: "magnifyingglass")
            }
            if let path = item.plannedURLs.first?.path ?? item.duplicateCopies.first?.url.path {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(path, forType: .string)
                } label: {
                    Label("Copy Path", systemImage: "doc.on.clipboard")
                }
            }
            Divider()
            Button(item.isSelected ? "Deselect" : "Select for Cleanup") {
                store.setSelection(for: item, isSelected: !item.isSelected)
            }
        }
    }
}

/// Detail panel revealed when a review row is expanded. Replaces the former
/// side inspector — evidence, planned Trash entries, and per-item actions now
/// live inline with the row they describe.
private struct ReviewRowDetail: View {
    let item: ReviewItem
    let store: ScanReviewStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(item.reason)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Label(ReviewRisk.risk(for: item.confidence).explanation, systemImage: ReviewRisk.risk(for: item.confidence).systemImage)
                .font(.caption.weight(.medium))
                .foregroundStyle(riskColor)

            ReviewRowDetailEvidence(
                category: item.category,
                contentHash: item.contentHash,
                location: item.location,
                bundleIdentifier: item.bundleIdentifier,
                lastOpenedDate: item.lastOpenedDate,
                includeRelatedAppData: store.includeRelatedAppData
            )

            if !item.duplicateCopies.isEmpty {
                DuplicateCopiesView(itemID: item.id, store: store)
            } else if !item.relatedData.isEmpty {
                RelatedDataView(relatedData: item.relatedData, store: store)
            }

            ReviewRowDetailPlannedEntries(itemID: item.id, store: store)

            HStack(spacing: 10) {
                Button {
                    store.preview(item)
                } label: {
                    Label("Preview", systemImage: "eye")
                }
                Button {
                    store.revealInFinder(item)
                } label: {
                    Label("Reveal in Finder", systemImage: "magnifyingglass")
                }
                Button {
                    store.openFirstPlannedURL(item)
                } label: {
                    Label("Open", systemImage: "arrow.up.forward.square")
                }
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(Color.primary.opacity(0.03))
    }

    private var riskColor: Color {
        switch ReviewRisk.risk(for: item.confidence) {
        case .low: .cleanerSuccessText
        case .review: .cleanerWarningText
        case .careful: .cleanerDangerText
        }
    }
}

private struct ReviewRowDetailEvidence: View {
    let category: CleanupCategory
    let contentHash: String?
    let location: String
    let bundleIdentifier: String?
    let lastOpenedDate: Date?
    let includeRelatedAppData: Bool

    var body: some View {
        switch category {
        case .duplicate:
            if let hash = contentHash {
                DetailLine(label: "Match", value: "Same size and SHA-256 hash", mono: hash)
            }
        case .largeFile:
            DetailLine(label: "Location", value: location, mono: nil)
        case .unusedApp:
            VStack(alignment: .leading, spacing: 4) {
                if let bundleIdentifier {
                    DetailLine(label: "Bundle", value: bundleIdentifier, mono: nil)
                }
                if let lastOpenedDate {
                    DetailLine(label: "Last opened", value: lastOpenedDate.formatted(date: .abbreviated, time: .omitted), mono: nil)
                }
                Text(includeRelatedAppData ? "Related app data is included with this app." : "Related app data stays unless deep uninstall is on.")
                    .font(.caption)
                    .foregroundStyle(includeRelatedAppData ? Color.cleanerWarning : .secondary)
            }
        case .cache:
            Text("Regenerable cache. macOS and apps rebuild this automatically as needed.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct PlannedURLRow: Identifiable {
    let id: Int
    let path: String
}

private struct ReviewRowDetailPlannedEntries: View {
    let itemID: ReviewItem.ID
    let store: ScanReviewStore

    private var plannedURLs: [URL] {
        guard let item = store.items.first(where: { $0.id == itemID }) else { return [] }
        return store.plannedURLs(for: item)
    }

    private var previewRows: [PlannedURLRow] {
        plannedURLs.prefix(6).enumerated().map { index, url in
            PlannedURLRow(id: index, path: url.path(percentEncoded: false))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Will be removed", systemImage: "trash")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if plannedURLs.isEmpty {
                Text("Select this item to add it to the cleanup plan.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(previewRows) { row in
                    Text(row.path)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if plannedURLs.count > 6 {
                    Text("\(plannedURLs.count - 6) more")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct DetailLine: View {
    let label: String
    let value: String
    let mono: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let mono {
                Text(mono)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }
}

private struct SafetyChip: View {
    let risk: ReviewRisk

    var body: some View {
        Label(risk.title, systemImage: risk.systemImage)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .help(risk.explanation)
    }

    private var color: Color {
        switch risk {
        case .low: .cleanerSuccessText
        case .review: .cleanerWarningText
        case .careful: .cleanerDangerText
        }
    }
}

private struct DuplicateCopiesView: View {
    let itemID: ReviewItem.ID
    let store: ScanReviewStore

    var body: some View {
        let copies = store.items.first(where: { $0.id == itemID })?.duplicateCopies ?? []
        VStack(alignment: .leading, spacing: 0) {
            ForEach(copies) { copy in
                DuplicateCopyRow(itemID: itemID, copy: copy, store: store)
            }
        }
        .padding(.leading, 8)
    }
}

private struct DuplicateCopyRow: View {
    let itemID: ReviewItem.ID
    let copy: DuplicateCopyReview
    @Bindable var store: ScanReviewStore

    var body: some View {
        HStack(spacing: 12) {
            Toggle("", isOn: $store[duplicateCopySelected: itemID, copyID: copy.id])
            .labelsHidden()
            .toggleStyle(.checkbox)
            .controlSize(.regular)
            .disabled(copy.isRecommendedKeep)
            .accessibilityLabel(copy.isRecommendedKeep ? "Keep \(copy.url.lastPathComponent)" : (copy.isSelected ? "Deselect \(copy.url.lastPathComponent)" : "Select \(copy.url.lastPathComponent)"))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(copy.url.lastPathComponent)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if copy.isRecommendedKeep {
                        Label("Keep", systemImage: "checkmark.shield")
                            .font(.caption)
                            .foregroundStyle(Color.cleanerSuccessText)
                    } else {
                        Label(copy.isSelected ? "Remove" : "Candidate", systemImage: copy.isSelected ? "trash" : "circle.dashed")
                            .font(.caption)
                            .foregroundStyle(copy.isSelected ? Color.cleanerWarningText : Color.cleanerSecondaryText)
                    }
                }
                Text(copy.url.deletingLastPathComponent().path(percentEncoded: false))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .layoutPriority(1)

            Spacer()

            Text(ByteCountFormatter.cleanerString(from: copy.bytes))
                .font(.caption)
                .foregroundStyle(.secondary)

            Menu {
                Button("Reveal in Finder") { store.revealInFinder(copy) }
                Button("Preview") { store.preview(copy) }
                Button("Open") { store.open(copy) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("More actions for \(copy.url.lastPathComponent)")
        }
        .padding(.vertical, 8)
    }
}

private struct RelatedDataView: View {
    let relatedData: [RelatedAppData]
    @Bindable var store: ScanReviewStore

    private var totalBytes: Int64 {
        relatedData.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("Also remove related data", isOn: $store.includeRelatedAppData)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Spacer()
                Text("\(counted(relatedData.count, "item")) · \(ByteCountFormatter.cleanerString(from: totalBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(store.includeRelatedAppData
                 ? "Matched by bundle identifier. Included in the plan and removed with the app."
                 : "Matched by bundle identifier. Turn on the switch to remove these with the app.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            ForEach(relatedData, id: \.rowID) { entry in
                HStack(spacing: 12) {
                    Image(systemName: "folder")
                        .foregroundStyle(.tertiary)
                        .frame(width: 16)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text(entry.kind)
                                .font(.subheadline.weight(.medium))
                            Text(entry.url.lastPathComponent)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Text(entry.url.deletingLastPathComponent().path(percentEncoded: false))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .layoutPriority(1)

                    Spacer()

                    Text(ByteCountFormatter.cleanerString(from: entry.sizeBytes))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button {
                        store.revealInFinder(forURL: entry.url)
                    } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Reveal in Finder")
                    .accessibilityLabel("Reveal \(entry.url.lastPathComponent) in Finder")
                }
                .opacity(store.includeRelatedAppData ? 1 : 0.55)
            }
        }
        .padding(.leading, 8)
    }
}
