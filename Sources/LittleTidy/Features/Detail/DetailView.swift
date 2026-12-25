import LittleTidyCore
import SwiftUI

struct DetailView: View {
    let store: ScanReviewStore
    let systemCare: SystemCareStore

    var body: some View {
        VStack(spacing: 0) {
            if let message = store.bulkSelectionUndoMessage {
                BulkSelectionUndoBanner(message: message, store: store)
                .padding(.horizontal, 16)
                .padding(.top, 10)
            }

            switch store.selectedSection {
            case .systemDiagnosis:
                SystemCareView(store: systemCare)
            case .smartCare:
                SmartCareView(store: store, systemCare: systemCare)
            case .overview:
                OverviewView(store: store)
            case .developerStorage:
                DeveloperStorageView(store: store)
            case .duplicates:
                ReviewListView(
                    title: "Duplicate Files",
                    subtitle: "Exact copies confirmed by content hash.",
                    category: .duplicate,
                    store: store
                )
            case .largeFiles:
                ReviewListView(
                    title: "Large Files",
                    subtitle: "Files above your size threshold.",
                    category: .largeFile,
                    store: store
                )
            case .unusedApps:
                ReviewListView(
                    title: "Applications",
                    subtitle: store.includeRelatedAppData ? "Includes matched support data when selected." : "App bundles only. Enable related data in Settings to include support files.",
                    category: .unusedApp,
                    store: store
                )
            case .caches:
                ReviewListView(
                    title: "Application Caches",
                    subtitle: "Rebuilt automatically when needed.",
                    category: .cache,
                    store: store
                )
            case .storage:
                StorageMapView(store: store)
            case .cleanupPlan:
                CleanupPlanView(store: store)
            }
        }
    }
}

private struct BulkSelectionUndoBanner: View {
    let message: String
    let store: ScanReviewStore

    var body: some View {
        HStack(spacing: 12) {
            Label(message, systemImage: "checkmark.circle")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.cleanerSuccessText)
            Spacer()
            Button("Undo") { store.undoBulkSelection() }
                .controlSize(.small)
            Button("View Cleanup Plan") { store.selectedSection = .cleanupPlan }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(10)
        .cleanerSubtleSurface()
    }
}
