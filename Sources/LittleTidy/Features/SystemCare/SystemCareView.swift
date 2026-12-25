import AppKit
import LittleTidyCore
import SwiftUI

struct SystemCareView: View {
    let store: SystemCareStore
    @State private var exploredLocation: StorageLocation?
    @State private var showingDeepCleaning = false
    @State private var showingWorktrees = false

    private var hasMeasurements: Bool { !store.measurements.isEmpty }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SystemCareHeader(
                    store: store,
                    hasMeasurements: hasMeasurements,
                    showingDeepCleaning: $showingDeepCleaning,
                    showingWorktrees: $showingWorktrees
                )
                if let message = store.message {
                    Text(message)
                        .font(.callout)
                        .textSelection(.enabled)
                        .padding(12)
                        .cleanerSurface()
                }
                SystemDiagnosisView(store: store, exploredLocation: $exploredLocation)
            }
            .padding(24)
        }
        .sheet(isPresented: $showingWorktrees) { WorktreeReviewView() }
        .sheet(isPresented: $showingDeepCleaning) {
            StorageFolderBrowser(root: StorageFolderBrowser.defaultDeepCleaningRoot, startInDeepCleaning: true)
        }
        .sheet(item: $exploredLocation) { location in StorageFolderBrowser(root: location) }
    }
}

private struct SystemCareHeader: View {
    let store: SystemCareStore
    let hasMeasurements: Bool
    @Binding var showingDeepCleaning: Bool
    @Binding var showingWorktrees: Bool

    private var subtitle: String? {
        store.scannedAt.map { "Last scan: \($0.formatted(date: .abbreviated, time: .shortened))" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CleanerPageHeader(SidebarSection.systemDiagnosis.title, subtitle: subtitle) {
                HStack(spacing: 8) {
                    if hasMeasurements {
                        Button(store.isScanning ? "Cancel" : "Rescan", systemImage: store.isScanning ? "xmark.circle" : "arrow.clockwise", action: store.scan)
                            .buttonStyle(.bordered)
                    } else {
                        Button(store.isScanning ? "Cancel" : "Scan Mac", systemImage: store.isScanning ? "xmark.circle" : "arrow.clockwise", action: store.scan)
                            .buttonStyle(.borderedProminent)
                    }
                    Button("Export Report", systemImage: "square.and.arrow.up", action: store.exportReport)
                        .buttonStyle(.bordered)
                        .disabled(store.scannedAt == nil || store.isScanning)
                }
            }

            HStack(spacing: 8) {
                if hasMeasurements {
                    Button("Deep Cleaning Explorer…", systemImage: "magnifyingglass.circle") {
                        showingDeepCleaning = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else {
                    Button("Deep Cleaning Explorer…", systemImage: "magnifyingglass.circle") {
                        showingDeepCleaning = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button("Agent Worktrees…", systemImage: "point.3.connected.trianglepath.dotted") {
                    showingWorktrees = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}

private struct SystemDiagnosisView: View {
    let store: SystemCareStore
    @Binding var exploredLocation: StorageLocation?

    private var sortedMeasurements: [StorageMeasurement] {
        store.measurements.sorted { ($0.bytes ?? -1) > ($1.bytes ?? -1) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if store.totalBytes > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("\(ByteCountFormatter.cleanerString(from: store.freeBytes)) free")
                            .font(.headline.monospacedDigit())
                        Spacer()
                        Text("\(ByteCountFormatter.cleanerString(from: store.totalBytes)) total")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(Color.cleanerSecondaryText)
                    }
                    ProgressView(value: Double(max(0, store.totalBytes - store.freeBytes)), total: Double(store.totalBytes))
                    Text("Folder sizes can overlap due to APFS clones, compression, and purgeable storage. These measurements are diagnostic, not a reclaimable total.")
                        .font(.caption)
                        .foregroundStyle(Color.cleanerSecondaryText)
                }
                .padding(14)
                .cleanerSurface()
            }

            if store.measurements.isEmpty && !store.isScanning {
                ContentUnavailableView(
                    "Find what uses your disk",
                    systemImage: "internaldrive",
                    description: Text("Scan Mac to measure known storage locations and identify access gaps.")
                )
            }

            if !sortedMeasurements.isEmpty {
                VStack(spacing: 0) {
                    ForEach(sortedMeasurements, id: \.rowID) { measurement in
                        StorageMeasurementRow(measurement: measurement, exploredLocation: $exploredLocation)
                        if measurement.id != sortedMeasurements.last?.id {
                            Divider().padding(.leading, 14)
                        }
                    }
                }
                .cleanerSurface()
            }

            if store.isScanning {
                ProgressView("Measuring storage…")
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct StorageMeasurementRow: View {
    let measurement: StorageMeasurement
    @Binding var exploredLocation: StorageLocation?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(measurement.location.name)
                    .font(.subheadline.weight(.semibold))
                Text(measurement.location.path)
                    .font(.caption.monospaced())
                    .foregroundStyle(Color.cleanerSecondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Text(measurement.location.explanation)
                    .font(.caption)
                    .foregroundStyle(Color.cleanerSecondaryText)
                    .lineLimit(2)
                if let issue = measurement.issue {
                    Text("Size unknown · \(issue)")
                        .font(.caption)
                        .foregroundStyle(Color.cleanerWarningText)
                        .lineLimit(2)
                        .help(issue)
                        .textSelection(.enabled)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 12)

            Text(measurement.bytes.map { ByteCountFormatter.cleanerString(from: $0) } ?? "Unknown")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(measurement.bytes == nil ? Color.cleanerSecondaryText : .primary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 76, alignment: .trailing)
                .layoutPriority(2)

            Button("Explore…") { exploredLocation = measurement.location }
                .controlSize(.small)
                .fixedSize()
                .layoutPriority(2)

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: measurement.location.path)])
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Reveal in Finder")
            .accessibilityLabel("Reveal \(measurement.location.name) in Finder")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}
