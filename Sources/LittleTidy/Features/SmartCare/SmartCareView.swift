import AppKit
import LittleTidyCore
import SwiftUI

struct SmartCareView: View {
    @ObservedObject var store: ScanReviewStore
    let systemCare: SystemCareStore

    @State private var showTrashSheet = false
    @State private var showCleanAllSheet = false
    @State private var openTrashSheetAfterCleanAll = false
    @State private var openTrashSheetAfterEveryday = false

    private var cards: [SmartCareCard] {
        store.smartCareCards(startupItemCount: systemCare.startup.count)
    }

    private var hasResults: Bool {
        store.hasCompletedScan || store.isScanning || !store.developerStorageInventory.items.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if store.isScanning {
                    SmartCareScanProgressView(
                        currentScanLocation: store.currentScanLocation,
                        statusMessage: store.statusMessage,
                        progress: store.progress
                    )
                }
                if hasResults {
                    let currentCards = cards
                    SmartCareSummaryPanel(
                        cards: currentCards,
                        store: store,
                        onPrepareCleanAll: {
                            store.prepareCleanAllSafe()
                            showCleanAllSheet = store.cleanAllPlan != nil
                        }
                    )
                    ForEach(SmartCareGroup.allCases) { group in
                        SmartCareGroupSection(
                            group: group,
                            cards: currentCards.filter { $0.cardID.group == group },
                            store: store
                        )
                    }
                    .environment(
                        \.smartCareEmptyTrashAction,
                        SmartCareEmptyTrashAction(ownerID: ObjectIdentifier(store)) { showTrashSheet = true }
                    )
                } else {
                    SmartCarePreScanView(
                        onScan: {
                            store.startSmartCareScan()
                            if !systemCare.isScanning { systemCare.scan() }
                        }
                    )
                }
            }
            .padding(24)
        }
        .navigationTitle("Smart Care")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                SmartCareScanButton(
                    isScanning: store.isScanning,
                    hasResults: hasResults,
                    onAction: {
                        if store.isScanning {
                            store.startOrCancelScan()
                        } else {
                            store.startSmartCareScan()
                            if !systemCare.isScanning { systemCare.scan() }
                        }
                    }
                )
            }
        }
        .sheet(isPresented: $showTrashSheet) {
            TrashEmptySheet(store: store)
        }
        .sheet(isPresented: $showCleanAllSheet, onDismiss: {
            store.dismissCleanAllSafe()
            if openTrashSheetAfterCleanAll {
                openTrashSheetAfterCleanAll = false
                showTrashSheet = true
            }
        }) {
            CleanAllSafeSheet(store: store) {
                openTrashSheetAfterCleanAll = true
            }
        }
        .sheet(item: $store.everydayReviewKind, onDismiss: {
            if openTrashSheetAfterEveryday {
                openTrashSheetAfterEveryday = false
                showTrashSheet = true
            }
        }) { kind in
            EverydayReviewSheet(kind: kind, store: store) {
                openTrashSheetAfterEveryday = true
                store.dismissEverydayReview()
            }
        }
        .sheet(isPresented: $store.showStartupItems) {
            StartupItemsSheet(store: store)
        }
        .sheet(isPresented: $store.showPermissionGuide, onDismiss: { store.recheckPermissions() }) {
            PermissionGuideSheet(store: store)
        }
        .onAppear {
            if store.trashPreview == nil && !store.trashNeedsAccess { store.refreshTrashPreview() }
            store.presentPermissionGuideIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.recheckPermissions()
        }
        .onChange(of: store.scanRoots) { _, _ in
            // A newly approved Downloads folder shows up without pressing Scan.
            if hasResults { store.scanEverydaySpace() }
        }
    }

    // MARK: - Toolbar

    private var subtitle: String {
        // Until the developer scan has produced something, its date is not a
        // real "last scanned" time.
        guard hasResults, !store.isScanning, store.hasCompletedScan,
              !store.isScanningDeveloperStorage, !store.developerStorageInventory.items.isEmpty else { return "" }
        let date = store.developerStorageInventory.scannedAt
        return "Scanned \(date.formatted(.relative(presentation: .named)))"
    }
}

private struct SmartCareScanButton: View {
    let isScanning: Bool
    let hasResults: Bool
    let onAction: () -> Void

    var body: some View {
        Button(action: onAction) {
            Label(
                isScanning ? "Cancel" : (hasResults ? "Scan Again" : "Scan"),
                systemImage: isScanning ? "xmark.circle" : (hasResults ? "arrow.clockwise" : "sparkle.magnifyingglass")
            )
            .labelStyle(.titleAndIcon)
        }
        .keyboardShortcut("r", modifiers: [.command])
    }
}

private struct SmartCareScanProgressView: View {
    let currentScanLocation: String?
    let statusMessage: String
    let progress: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(currentScanLocation.map { "Reading \($0)" } ?? statusMessage)
                    .font(.callout)
                    .foregroundStyle(Color.cleanerSecondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            ProgressView(value: progress)
            Text("Nothing is removed during a scan.")
                .font(.subheadline)
                .foregroundStyle(Color.cleanerSecondaryText)
        }
        .padding(16)
        .cleanerInteractiveSurface(cornerRadius: 12)
    }
}

private struct SmartCarePreScanView: View {
    let onScan: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            SmartCareTile(symbol: "sparkles", tint: Color.accentColor, fill: Color.accentColor.opacity(0.14), size: 56)
            Text("Check your Mac").font(.title2.weight(.semibold))
            Text("One scan reads caches, developer data, AI tools, the Trash, apps and snapshots. Nothing is removed until you confirm.")
                .font(.callout)
                .foregroundStyle(Color.cleanerSecondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button(action: onScan) {
                Label("Scan", systemImage: "sparkle.magnifyingglass")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }
}

private struct SmartCareSummaryPanel: View {
    let cards: [SmartCareCard]
    @ObservedObject var store: ScanReviewStore
    let onPrepareCleanAll: () -> Void

    var body: some View {
        let headline = SmartCareBuilder.headline(for: cards)
        let candidate = store.cleanAllCandidate
        let permanentBytes = candidate.irreversibleItems.reduce(Int64(0)) { $0 + $1.bytes }

        HStack(alignment: .top, spacing: 0) {
            SmartCareSafeBlock(
                safeBytes: headline.safeBytes,
                isScanningDeveloperStorage: store.isScanningDeveloperStorage,
                candidate: candidate,
                permanentBytes: permanentBytes,
                canCleanAllSafe: store.canCleanAllSafe,
                onPrepareCleanAll: onPrepareCleanAll
            )
            Divider()
            SmartCareReviewBlock(reviewBytes: headline.reviewBytes)
        }
        .cleanerInteractiveSurface(cornerRadius: 14)
    }
}

private struct SmartCareSafeBlock: View {
    let safeBytes: Int64
    let isScanningDeveloperStorage: Bool
    let candidate: SmartCareCleanPlan
    let permanentBytes: Int64
    let canCleanAllSafe: Bool
    let onPrepareCleanAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                SmartCareTile(symbol: "checkmark.shield", tint: Color.cleanerSuccessText, fill: Color.cleanerSuccess.opacity(0.18), size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    if isScanningDeveloperStorage {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Scanning…").font(.system(size: 22, weight: .semibold)).foregroundStyle(Color.cleanerSecondaryText)
                        }
                        .frame(height: 40, alignment: .leading)
                    } else {
                        SmartCareNumber(bytes: safeBytes, size: 34)
                    }
                    Text("you can clean safely").font(.body.weight(.medium))
                }
            }
            Text("Recommended items only. Most are rebuilt by the tools that made them.")
                .font(.subheadline)
                .foregroundStyle(Color.cleanerSecondaryText)

            Button(action: onPrepareCleanAll) {
                HStack(spacing: 6) {
                    if candidate.hasIrreversibleItems { Image(systemName: "exclamationmark.triangle.fill") }
                    Text(candidate.isEmpty ? "Nothing safe to clean" : "Clean \(ByteCountFormatter.cleanerString(from: candidate.totalBytes)) Safely…")
                }
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(!canCleanAllSafe)
            .accessibilityLabel(candidate.isEmpty ? "Nothing safe to clean" : "Clean \(ByteCountFormatter.cleanerString(from: candidate.totalBytes)) safely")

            if permanentBytes > 0 {
                Label("Includes \(ByteCountFormatter.cleanerString(from: permanentBytes)) removed for good.", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(Color.cleanerDangerText)
            }
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SmartCareReviewBlock: View {
    let reviewBytes: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                SmartCareTile(symbol: "eye", tint: Color.cleanerInfoText, fill: Color.cleanerInfo.opacity(0.18), size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    SmartCareNumber(bytes: reviewBytes, size: 34)
                    Text("to review first").font(.body.weight(.medium))
                }
            }
            Text("You decide item by item. Open Review on a card.")
                .font(.subheadline)
                .foregroundStyle(Color.cleanerSecondaryText)
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SmartCareEmptyTrashAction: Equatable {
    let ownerID: ObjectIdentifier?
    let perform: () -> Void

    init(ownerID: ObjectIdentifier? = nil, perform: @escaping () -> Void = {}) {
        self.ownerID = ownerID
        self.perform = perform
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.ownerID == rhs.ownerID
    }

    func callAsFunction() {
        perform()
    }
}

private extension EnvironmentValues {
    @Entry var smartCareEmptyTrashAction = SmartCareEmptyTrashAction()
}

private struct SmartCareGroupSection: View {
    let group: SmartCareGroup
    let cards: [SmartCareCard]
    @ObservedObject var store: ScanReviewStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(group.title).font(.title3.weight(.semibold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 14, alignment: .top)], spacing: 14) {
                ForEach(cards) { card in
                    SmartCareGroupCardRow(
                        card: card,
                        store: store
                    )
                }
            }
        }
    }
}

private struct SmartCareGroupCardRow: View {
    let card: SmartCareCard
    @ObservedObject var store: ScanReviewStore
    @Environment(\.smartCareEmptyTrashAction) private var onEmptyTrash

    private var isBusy: Bool {
        store.isScanning || store.isScanningDeveloperStorage || store.isCleaningDeveloperStorage
    }

    private var permanentBytes: Int64 {
        guard card.cardID == .developer || card.cardID == .aiTools else { return 0 }
        return store.cleanAllCandidate.irreversibleItems
            .filter { SmartCareCleanPlanner.cardID(for: $0) == card.cardID }
            .reduce(Int64(0)) { $0 + $1.bytes }
    }

    var body: some View {
        SmartCareCardView(
            card: card,
            leftOutCount: card.leftOutCount,
            leftOutBytes: card.leftOutBytes,
            permanentBytes: permanentBytes,
            isBusy: isBusy,
            review: { store.reviewSmartCare(card) },
            clean: { store.prepareSmartCareClean(card) },
            allowAccess: { store.showPermissionGuide = true },
            chooseFolder: { store.chooseFolders() },
            openTrash: { store.openTrash() },
            emptyTrash: { onEmptyTrash() }
        )
    }
}
