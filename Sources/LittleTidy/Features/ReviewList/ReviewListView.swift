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
    let items: [ReviewItem]
    var category: CleanupCategory?
    @ObservedObject var store: ScanReviewStore
    var headerStyle: HeaderStyle = .large
    @State private var showingCacheSelectionConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if headerStyle == .large {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.title2.weight(.semibold))
                            Text(subtitle)
                                .foregroundStyle(.secondary)
                                .font(.caption)
                        }
                        Spacer()
                        ReviewSelectionSummary(store: store)
                        SortPicker(store: store)
                    }

                    ReviewBatchToolbar(
                        store: store,
                        visibleItems: filteredItems,
                        category: category,
                        selectReviewedCaches: {
                            showingCacheSelectionConfirmation = true
                        }
                    )

                    if category == .cache {
                        CacheReviewPanel(store: store, items: filteredItems) {
                            showingCacheSelectionConfirmation = true
                        }
                    }

                    if category == .largeFile {
                        HStack(spacing: 8) {
                            Text("Minimum size:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ForEach([100_000_000, 250_000_000, 500_000_000, 1_000_000_000] as [Int64], id: \.self) { size in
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
                            Spacer()
                            Text("Scanning: \(store.scanRoots.map(\.lastPathComponent).joined(separator: ", "))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }

                    if category == .duplicate {
                        HStack(spacing: 8) {
                            Text("Min duplicate size: \(ByteCountFormatter.cleanerString(from: store.minimumDuplicateSize))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("Scanning: \(store.scanRoots.map(\.lastPathComponent).joined(separator: ", "))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 10)

                Divider()
            }

            ReviewListContent(
                filteredItems: filteredItems,
                category: category,
                hasActiveFilter: hasActiveFilter,
                store: store
            )
        }
        .onAppear {
            if category == .unusedApp {
                store.refreshApplicationsIfNeeded()
            }
        }
        .confirmationDialog(
            "Select reviewed caches?",
            isPresented: $showingCacheSelectionConfirmation,
            titleVisibility: .visible
        ) {
            let visibleCacheItems = filteredItems.filter { $0.category == .cache }
            Button("Select \(visibleCacheItems.count) Visible Cache Items") {
                store.selectVisibleReviewedItems(visibleCacheItems, includeCaches: true)
            }
            .disabled(visibleCacheItems.isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            let visibleCacheItems = filteredItems.filter { $0.category == .cache }
            let bytes = visibleCacheItems.reduce(Int64(0)) { $0 + $1.bytes }
            Text("\(visibleCacheItems.count) visible cache items, \(ByteCountFormatter.cleanerString(from: bytes)) will be selected. Nothing moves to Trash until you confirm the Cleanup Plan.")
        }
    }

    private var filteredItems: [ReviewItem] {
        guard headerStyle == .large else {
            return items
        }
        return store.visibleReviewItems(from: items)
    }

    private var hasActiveFilter: Bool {
        headerStyle == .large && (store.reviewFilterScope != .all || !store.reviewSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

private struct ReviewListContent: View {
    let filteredItems: [ReviewItem]
    let category: CleanupCategory?
    let hasActiveFilter: Bool
    @ObservedObject var store: ScanReviewStore

    private var emptyTitle: String {
        hasActiveFilter ? "No Matching Items" : "No Items Found"
    }

    private var emptyDescription: String {
        hasActiveFilter ? "Adjust search or filter scope to show more results." : "Run a scan or choose another category."
    }

    var body: some View {
        if (store.isScanning && filteredItems.isEmpty) || (category == .unusedApp && store.isLoadingApplications && filteredItems.isEmpty) {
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
        } else if filteredItems.isEmpty {
            ContentUnavailableView {
                Label(emptyTitle, systemImage: hasActiveFilter ? "line.3.horizontal.decrease.circle" : "magnifyingglass")
            } description: {
                Text(emptyDescription)
            } actions: {
                if !hasActiveFilter {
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else {
            List {
                ForEach(filteredItems) { item in
                    ReviewExpandableRow(item: item, store: store)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
    }
}

private struct ReviewExpandableRow: View {
    let item: ReviewItem
    @ObservedObject var store: ScanReviewStore
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ReviewRow(
                item: item,
                store: store,
                isSelected: item.isSelected,
                isExpanded: isExpanded,
                setSelection: { store.setSelection(for: item, isSelected: $0) },
                toggleExpansion: { isExpanded.toggle() }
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

private struct ReviewSelectionSummary: View {
    @ObservedObject var store: ScanReviewStore

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text("Selected")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(ByteCountFormatter.cleanerString(from: store.selectedBytes))
                .font(.headline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Selected total \(ByteCountFormatter.cleanerString(from: store.selectedBytes))")
    }
}

private struct CacheReviewPanel: View {
    @ObservedObject var store: ScanReviewStore
    let items: [ReviewItem]
    let selectReviewedCaches: () -> Void

    private var preview: BulkSelectionPreview {
        store.reviewedCachesSelectionPreview
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Review caches before selecting", systemImage: "shippingbox")
                        .font(.headline)
                    Text("Caches are safe to remove and rebuild automatically, but they can dominate cleanup size. Skim them before adding to the plan.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    selectReviewedCaches()
                } label: {
                    Label("Select Caches", systemImage: "checkmark.circle")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!preview.hasItems)
            }

            HStack(spacing: 18) {
                CacheMetric(label: "Groups", value: "\(preview.itemCount)")
                CacheMetric(label: "Files & folders", value: "\(preview.filesystemEntryCount)")
                CacheMetric(label: "Can be freed", value: ByteCountFormatter.cleanerString(from: preview.bytes))
            }

            if !items.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Largest cache groups")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(Array(items.prefix(3))) { item in
                        HStack {
                            Text(item.title)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(ByteCountFormatter.cleanerString(from: item.bytes))
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption)
                    }
                }
            }
        }
        .padding(16)
        .cleanerSurface()
    }
}

private struct CacheMetric: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline)
        }
    }
}

private struct SortPicker: View {
    @ObservedObject var store: ScanReviewStore

    var body: some View {
        Picker("Sort", selection: $store.reviewSortOption) {
            ForEach(ReviewSortOption.allCases) { option in
                Text(option.title).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
        .frame(maxWidth: 420)
    }
}

private struct ReviewBatchToolbar: View {
    @ObservedObject var store: ScanReviewStore
    let visibleItems: [ReviewItem]
    let category: CleanupCategory?
    let selectReviewedCaches: () -> Void

    private var visibleSafeCount: Int {
        visibleItems.filter { $0.confidence == .high && $0.category != .cache }.count
    }

    private var visibleCacheCount: Int {
        visibleItems.filter { $0.category == .cache && $0.confidence == .high }.count
    }

    private var canSelectSafe: Bool {
        category == .cache ? visibleCacheCount > 0 : visibleSafeCount > 0
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                ReviewFilterPicker(store: store)
                    .pickerStyle(.segmented)
                    .fixedSize()

                ReviewBatchSummary(visibleItems: visibleItems, store: store)
                    .fixedSize()

                Spacer(minLength: 0)

                ReviewBatchActions(
                    store: store,
                    visibleItems: visibleItems,
                    category: category,
                    canSelectSafe: canSelectSafe,
                    selectReviewedCaches: selectReviewedCaches
                )
                .fixedSize()
            }

            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    ReviewFilterPicker(store: store)
                        .pickerStyle(.segmented)
                        .fixedSize()

                    ReviewFilterPicker(store: store)
                        .pickerStyle(.menu)
                        .fixedSize()
                }

                HStack(spacing: 12) {
                    ReviewBatchSummary(visibleItems: visibleItems, store: store)

                    Spacer(minLength: 0)

                    ReviewBatchActions(
                        store: store,
                        visibleItems: visibleItems,
                        category: category,
                        canSelectSafe: canSelectSafe,
                        selectReviewedCaches: selectReviewedCaches
                    )
                    .fixedSize()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .controlSize(.small)
    }
}

private struct ReviewFilterPicker: View {
    @ObservedObject var store: ScanReviewStore

    var body: some View {
        Picker("Filter", selection: $store.reviewFilterScope) {
            ForEach(ReviewFilterScope.allCases) { scope in
                Text(scope.title).tag(scope)
            }
        }
        .labelsHidden()
    }
}

private struct ReviewBatchActions: View {
    @ObservedObject var store: ScanReviewStore
    let visibleItems: [ReviewItem]
    let category: CleanupCategory?
    let canSelectSafe: Bool
    let selectReviewedCaches: () -> Void

    var body: some View {
        HStack(spacing: 12) {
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
                    selectReviewedCaches()
                } else {
                    store.selectHighConfidence(in: visibleItems)
                }
            } label: {
                Label("Select Safe", systemImage: "checkmark.seal")
            }
            .disabled(!canSelectSafe)
            .help("Selects the high-confidence items shown here.")

            Button {
                store.deselectVisibleItems(visibleItems)
            } label: {
                Label("Deselect All", systemImage: "minus.circle")
            }
            .disabled(visibleItems.isEmpty)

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
    let visibleItems: [ReviewItem]
    @ObservedObject var store: ScanReviewStore

    var body: some View {
        Text("\(visibleItems.count) items · \(store.visibleSelectedCount(from: visibleItems)) selected (\(ByteCountFormatter.cleanerString(from: store.visibleSelectedBytes(from: visibleItems))))")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

private struct ReviewRow: View {
    let item: ReviewItem
    @ObservedObject var store: ScanReviewStore
    let isSelected: Bool
    let isExpanded: Bool
    let setSelection: (Bool) -> Void
    let toggleExpansion: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Toggle("Select \(item.title)", isOn: Binding(
                get: { isSelected },
                set: { newValue in setSelection(newValue) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .help(isSelected ? "Remove from cleanup plan" : "Add to cleanup plan")

            Image(systemName: iconName(for: item.category))
                .foregroundStyle(.secondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(item.title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    SafetyChip(risk: ReviewRisk.risk(for: item.confidence))
                }

                Text(item.location)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .layoutPriority(1)

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(ByteCountFormatter.cleanerString(from: item.bytes))
                    .font(.body.monospacedDigit())

                if !item.detail.isEmpty && item.detail != item.title {
                    Text(item.detail)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 100, alignment: .trailing)

            Button(action: toggleExpansion) {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(isExpanded ? "Hide details" : "Show details")
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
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
            Button(isSelected ? "Deselect" : "Select for Cleanup") {
                setSelection(!isSelected)
            }
        }
    }

    private func iconName(for category: CleanupCategory) -> String {
        switch category {
        case .duplicate: return "doc.on.doc"
        case .largeFile: return "internaldrive"
        case .unusedApp: return "app.badge"
        case .cache: return "shippingbox"
        }
    }
}

/// Detail panel revealed when a review row is expanded. Replaces the former
/// side inspector — evidence, planned Trash entries, and per-item actions now
/// live inline with the row they describe.
private struct ReviewRowDetail: View {
    let item: ReviewItem
    @ObservedObject var store: ScanReviewStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(item.reason)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Label(ReviewRisk.risk(for: item.confidence).explanation, systemImage: ReviewRisk.risk(for: item.confidence).systemImage)
                .font(.caption.weight(.medium))
                .foregroundStyle(riskColor)

            ReviewRowDetailEvidence(
                item: item,
                includeRelatedAppData: store.includeRelatedAppData
            )

            if !item.duplicateCopies.isEmpty {
                DuplicateCopiesView(item: item, store: store)
            } else if !item.relatedData.isEmpty {
                RelatedDataView(item: item, store: store)
            }

            ReviewRowDetailPlannedEntries(plannedURLs: store.plannedURLs(for: item))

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
        case .low: .cleanerSuccess
        case .review: .cleanerWarning
        case .careful: .cleanerDanger
        }
    }
}

private struct ReviewRowDetailEvidence: View {
    let item: ReviewItem
    let includeRelatedAppData: Bool

    var body: some View {
        switch item.category {
        case .duplicate:
            if let hash = item.contentHash {
                DetailLine(label: "Match", value: "Same size and SHA-256 hash", mono: hash)
            }
        case .largeFile:
            DetailLine(label: "Location", value: item.location, mono: nil)
        case .unusedApp:
            VStack(alignment: .leading, spacing: 4) {
                if let bundleIdentifier = item.bundleIdentifier {
                    DetailLine(label: "Bundle", value: bundleIdentifier, mono: nil)
                }
                if let lastOpenedDate = item.lastOpenedDate {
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
    let plannedURLs: [URL]

    private var previewRows: [PlannedURLRow] {
        plannedURLs.prefix(6).enumerated().map { index, url in
            PlannedURLRow(id: index, path: url.path(percentEncoded: false))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Moves to Trash", systemImage: "trash")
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
        case .low: .cleanerSuccess
        case .review: .cleanerWarning
        case .careful: .cleanerDanger
        }
    }
}

private struct DuplicateCopiesView: View {
    let item: ReviewItem
    @ObservedObject var store: ScanReviewStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(item.duplicateCopies) { copy in
                HStack(spacing: 12) {
                    Toggle("", isOn: Binding(
                        get: { copy.isSelected },
                        set: { store.setDuplicateCopySelection(item: item, copy: copy, isSelected: $0) }
                    ))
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
                                    .foregroundStyle(Color.cleanerSuccess)
                            } else {
                                Label(copy.isSelected ? "Move to Trash" : "Candidate", systemImage: copy.isSelected ? "trash" : "circle.dashed")
                                    .font(.caption)
                                    .foregroundStyle(copy.isSelected ? Color.cleanerWarning : Color.secondary)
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
        .padding(.leading, 8)
    }
}

private struct RelatedDataView: View {
    let item: ReviewItem
    @ObservedObject var store: ScanReviewStore

    private var totalBytes: Int64 {
        item.relatedData.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("Also remove related data", isOn: $store.includeRelatedAppData)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                Spacer()
                Text("\(item.relatedData.count) items · \(ByteCountFormatter.cleanerString(from: totalBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(store.includeRelatedAppData
                 ? "Matched by bundle identifier. Included in the plan and moved to Trash with the app."
                 : "Matched by bundle identifier. Turn on the switch to move these with the app.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            ForEach(item.relatedData, id: \.rowID) { entry in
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
                        Image(systemName: "ellipsis.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .opacity(store.includeRelatedAppData ? 1 : 0.55)
            }
        }
        .padding(.leading, 8)
    }
}
