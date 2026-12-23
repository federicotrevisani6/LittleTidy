import AppKit
import LittleTidyCore
import SwiftUI

struct OverviewView: View {
    let store: ScanReviewStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                OverviewHeaderView(store: store)

                OverviewStorageBreakdownBar(store: store)

                if !store.permissionReadinessItems.isEmpty && store.hasPermissionWarnings {
                    PermissionBanner(items: store.permissionReadinessItems)
                }

                OverviewCategoryBreakdownSection(store: store)

                if !store.folderUsage.isEmpty {
                    OverviewLargestFoldersSection(store: store)
                }
            }
            .padding(24)
        }
    }
}

// MARK: - Header

private struct OverviewHeaderView: View {
    let store: ScanReviewStore

    private var fileCleanupBytes: Int64 {
        store.reclaimableBytes(for: .cache) + store.reclaimableBytes(for: .duplicate)
    }

    private var totalReclaimableBytes: Int64 {
        fileCleanupBytes + store.recommendedDeveloperReclaimableBytes
    }

    private var recommendationSummary: String {
        let formattedTotal = ByteCountFormatter.cleanerString(from: totalReclaimableBytes)
        if fileCleanupBytes > 0, store.recommendedDeveloperReclaimableBytes > 0 {
            return "\(formattedTotal) recommended across file cleanup and developer storage."
        }
        if store.recommendedDeveloperReclaimableBytes > 0 {
            return "\(formattedTotal) recommended in developer storage. Review it before cleaning."
        }
        return "\(formattedTotal) recommended across caches and verified duplicates."
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("System Storage Overview")
                    .font(.title2.weight(.semibold))

                if store.isScanning {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text(store.statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if totalReclaimableBytes > 0 {
                    Text(recommendationSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Scanned locations up to date. No pending cleanup items.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            if !store.isScanning {
                OverviewRecommendedCleanupAction(
                    fileCleanupBytes: fileCleanupBytes,
                    developerBytes: store.recommendedDeveloperReclaimableBytes,
                    store: store
                )
            }

            Button {
                store.startOrCancelScan()
            } label: {
                Label(
                    store.isScanning ? "Cancel Scan" : "Scan Now",
                    systemImage: store.isScanning ? "xmark.circle" : "arrow.triangle.2.circlepath"
                )
            }
            .buttonStyle(.bordered)
        }
    }
}

private struct OverviewRecommendedCleanupAction: View {
    let fileCleanupBytes: Int64
    let developerBytes: Int64
    let store: ScanReviewStore

    var body: some View {
        if fileCleanupBytes > 0, developerBytes > 0 {
            Menu {
                Button {
                    store.selectedSection = .developerStorage
                } label: {
                    Label(
                        "Developer Storage · \(ByteCountFormatter.cleanerString(from: developerBytes))",
                        systemImage: "hammer"
                    )
                }

                Button {
                    store.selectSuggested()
                    store.selectedSection = .cleanupPlan
                } label: {
                    Label(
                        "Files & Caches · \(ByteCountFormatter.cleanerString(from: fileCleanupBytes))",
                        systemImage: "trash"
                    )
                }
            } label: {
                Label("Review Recommendations", systemImage: "checkmark.seal")
            }
            .menuStyle(.borderlessButton)
            .buttonStyle(.borderedProminent)
        } else if developerBytes > 0 {
            Button {
                store.selectedSection = .developerStorage
            } label: {
                Label(
                    "Review Developer Cleanup (\(ByteCountFormatter.cleanerString(from: developerBytes)))",
                    systemImage: "hammer"
                )
            }
            .buttonStyle(.borderedProminent)
        } else if fileCleanupBytes > 0 {
            Button {
                store.selectSuggested()
                store.selectedSection = .cleanupPlan
            } label: {
                Label(
                    "Review File Cleanup (\(ByteCountFormatter.cleanerString(from: fileCleanupBytes)))",
                    systemImage: "trash"
                )
            }
            .buttonStyle(.borderedProminent)
        }
    }
}

// MARK: - Segmented Storage Bar

private struct OverviewStorageBreakdownBar: View {
    let store: ScanReviewStore

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Storage Breakdown")
                    .font(.headline)
                Spacer()
                Text("\(ByteCountFormatter.cleanerString(from: store.scannedBytes + store.totalDeveloperBytes)) analyzed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geometry in
                let total = max(1, Double(store.scannedBytes + store.totalDeveloperBytes))
                let devWidth = CGFloat(Double(store.totalDeveloperBytes) / total) * geometry.size.width
                let cacheWidth = CGFloat(Double(store.reclaimableBytes(for: .cache)) / total) * geometry.size.width
                let dupWidth = CGFloat(Double(store.reclaimableBytes(for: .duplicate)) / total) * geometry.size.width
                let largeWidth = CGFloat(Double(store.reclaimableBytes(for: .largeFile)) / total) * geometry.size.width
                let appWidth = CGFloat(Double(store.reclaimableBytes(for: .unusedApp)) / total) * geometry.size.width

                HStack(spacing: 2) {
                    if devWidth > 0 {
                        Rectangle()
                            .fill(Color.blue)
                            .frame(width: max(3, devWidth))
                    }
                    if cacheWidth > 0 {
                        Rectangle()
                            .fill(Color.green)
                            .frame(width: max(3, cacheWidth))
                    }
                    if dupWidth > 0 {
                        Rectangle()
                            .fill(Color.orange)
                            .frame(width: max(3, dupWidth))
                    }
                    if largeWidth > 0 {
                        Rectangle()
                            .fill(Color.purple)
                            .frame(width: max(3, largeWidth))
                    }
                    if appWidth > 0 {
                        Rectangle()
                            .fill(Color.pink)
                            .frame(width: max(3, appWidth))
                    }
                    Rectangle()
                        .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.2))
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .frame(height: 14)

            HStack(spacing: 16) {
                LegendItem(color: .blue, title: "Developer", size: store.totalDeveloperBytes)
                LegendItem(color: .green, title: "Caches", size: store.reclaimableBytes(for: .cache))
                LegendItem(color: .orange, title: "Duplicates", size: store.reclaimableBytes(for: .duplicate))
                LegendItem(color: .purple, title: "Large Files", size: store.reclaimableBytes(for: .largeFile))
                LegendItem(color: .pink, title: "Apps", size: store.reclaimableBytes(for: .unusedApp))
            }
        }
        .padding(16)
        .cleanerSurface()
    }
}

// MARK: - Category Breakdown Table

private struct OverviewCategoryBreakdownSection: View {
    let store: ScanReviewStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Categories")
                .font(.headline)

            VStack(spacing: 0) {
                CategoryRow(
                    title: "Developer Storage",
                    detail: "Xcode data, simulators, package caches, AI models, caches, and sessions",
                    systemImage: "hammer",
                    color: .blue,
                    totalBytes: store.totalDeveloperBytes,
                    reclaimableBytes: store.recommendedDeveloperReclaimableBytes,
                    targetSection: .developerStorage,
                    store: store
                )

                Divider()

                CategoryRow(
                    title: "Application Caches",
                    detail: "User application caches in ~/Library/Caches and developer tool caches",
                    systemImage: "shippingbox",
                    color: .green,
                    totalBytes: store.reclaimableBytes(for: .cache),
                    reclaimableBytes: store.reclaimableBytes(for: .cache),
                    targetSection: .caches,
                    store: store
                )

                Divider()

                CategoryRow(
                    title: "Duplicate Files",
                    detail: "Exact byte-for-byte duplicate copies verified by SHA-256 hash",
                    systemImage: "doc.on.doc",
                    color: .orange,
                    totalBytes: store.reclaimableBytes(for: .duplicate),
                    reclaimableBytes: store.reclaimableBytes(for: .duplicate),
                    targetSection: .duplicates,
                    store: store
                )

                Divider()

                CategoryRow(
                    title: "Large Files",
                    detail: "Files, disk images, and archives exceeding the threshold",
                    systemImage: "internaldrive",
                    color: .purple,
                    totalBytes: store.reclaimableBytes(for: .largeFile),
                    reclaimableBytes: store.reclaimableBytes(for: .largeFile),
                    targetSection: .largeFiles,
                    store: store
                )

                Divider()

                CategoryRow(
                    title: "Applications",
                    detail: "Installed applications and associated ~/Library support data",
                    systemImage: "app.badge",
                    color: .pink,
                    totalBytes: store.reclaimableBytes(for: .unusedApp),
                    reclaimableBytes: store.reclaimableBytes(for: .unusedApp),
                    targetSection: .unusedApps,
                    store: store
                )

                Divider()

                CategoryRow(
                    title: "Storage Map",
                    detail: "Hierarchical squarified treemap of your largest folders",
                    systemImage: "chart.pie",
                    color: .teal,
                    totalBytes: store.scannedBytes,
                    reclaimableBytes: nil,
                    targetSection: .storage,
                    store: store
                )
            }
            .cleanerSurface()
        }
    }
}

// MARK: - Largest Folders Section

private struct OverviewLargestFoldersSection: View {
    let store: ScanReviewStore

    var body: some View {
        let topFolders = Array(store.folderUsage.prefix(5))
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Largest Folders")
                    .font(.headline)
                Spacer()
                Button {
                    store.selectedSection = .storage
                } label: {
                    Text("View Full Treemap →")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }

            VStack(spacing: 0) {
                ForEach(topFolders, id: \.rowID) { folder in
                    HStack(spacing: 12) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.secondary)
                            .frame(width: 18)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(folder.url.lastPathComponent)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(folder.url.deletingLastPathComponent().path(percentEncoded: false))
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer()

                        Text(ByteCountFormatter.cleanerString(from: folder.bytes))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)

                        Button {
                            store.revealInFinder(forURL: folder.url)
                        } label: {
                            Image(systemName: "magnifyingglass")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Reveal in Finder")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)

                    if folder.id != topFolders.last?.id {
                        Divider()
                    }
                }
            }
            .cleanerSurface()
        }
    }
}

// MARK: - Subviews

private struct LegendItem: View {
    let color: Color
    let title: String
    let size: Int64

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(ByteCountFormatter.cleanerString(from: size))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }
}

private struct CategoryRow: View {
    let title: String
    let detail: String
    let systemImage: String
    let color: Color
    let totalBytes: Int64
    let reclaimableBytes: Int64?
    let targetSection: SidebarSection
    let store: ScanReviewStore

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.body)
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(color.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(ByteCountFormatter.cleanerString(from: totalBytes))
                    .font(.subheadline.monospacedDigit())

                if let reclaim = reclaimableBytes, reclaim > 0 {
                    Text("\(ByteCountFormatter.cleanerString(from: reclaim)) reclaimable")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.cleanerSuccess)
                }
            }

            Button {
                store.selectedSection = targetSection
            } label: {
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture { store.selectedSection = targetSection }
    }
}

private struct PermissionBanner: View {
    let items: [PermissionReadinessItem]

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Permissions & Full Disk Access", systemImage: "lock.shield")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.cleanerWarning)

                ForEach(items, id: \.id) { item in
                    Text("• \(item.title): \(item.detail)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let hint = FullDiskAccess.settingsHint {
                    Text(hint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button("System Settings…") {
                FullDiskAccess.openPrivacySettings()
            }
            .controlSize(.small)
        }
        .padding(12)
        .cleanerSubtleSurface()
    }
}
