import LittleTidyCore
import SwiftUI

struct SidebarView: View {
    @Bindable var store: ScanReviewStore

    var body: some View {
        List(selection: $store.selectedSection) {
            ForEach(SidebarSection.Group.allCases) { group in
                SidebarGroupSection(group: group, store: store)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("LittleTidy")
    }
}

private struct SidebarGroupSection: View {
    let group: SidebarSection.Group
    let store: ScanReviewStore

    var body: some View {
        Section(group.title) {
            ForEach(group.sections) { section in
                SidebarRow(section: section, store: store)
                    .tag(section)
            }
        }
    }
}

private struct SidebarRow: View {
    let section: SidebarSection
    let store: ScanReviewStore

    var body: some View {
        Label(section.title, systemImage: section.systemImage)
            .badge(badgeText(for: section))
    }

    private func badgeText(for section: SidebarSection) -> String {
        switch section {
        case .systemDiagnosis, .maintenance, .protection:
            return ""
        case .smartCare:
            if store.isScanning { return "…" }
            let safe = store.smartCareSafeBytes
            return safe > 0 ? ByteCountFormatter.cleanerString(from: safe) : ""
        case .overview:
            if store.isScanning { return "…" }
            let total = store.reclaimableBytes(for: .cache) + store.reclaimableBytes(for: .duplicate) + store.recommendedDeveloperReclaimableBytes
            return total > 0 ? ByteCountFormatter.cleanerString(from: total) : ""
        case .developerStorage:
            if store.isScanningDeveloperStorage { return "…" }
            return store.totalDeveloperBytes > 0 ? ByteCountFormatter.cleanerString(from: store.totalDeveloperBytes) : ""
        case .duplicates:
            let bytes = store.reclaimableBytes(for: .duplicate)
            return bytes > 0 ? ByteCountFormatter.cleanerString(from: bytes) : ""
        case .largeFiles:
            let bytes = store.reclaimableBytes(for: .largeFile)
            return bytes > 0 ? ByteCountFormatter.cleanerString(from: bytes) : ""
        case .unusedApps:
            let bytes = store.reclaimableBytes(for: .unusedApp)
            return bytes > 0 ? ByteCountFormatter.cleanerString(from: bytes) : ""
        case .caches:
            let bytes = store.reclaimableBytes(for: .cache)
            return bytes > 0 ? ByteCountFormatter.cleanerString(from: bytes) : ""
        case .storage:
            return store.folderUsage.isEmpty ? "" : "\(store.folderUsage.count)"
        case .cleanupPlan:
            return store.selectedItems.isEmpty ? "" : "\(store.selectedItems.count)"
        }
    }
}
