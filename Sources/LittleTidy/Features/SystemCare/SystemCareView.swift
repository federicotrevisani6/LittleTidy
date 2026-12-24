import AppKit
import LittleTidyCore
import SwiftUI

struct SystemCareView: View {
    let store: SystemCareStore
    @State private var exploredLocation: StorageLocation?
    @State private var showingDeepCleaning = false
    @State private var showingWorktrees = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SystemCareHeader(store: store)
                if let message = store.message {
                    Text(message).font(.callout).textSelection(.enabled).padding(12).cleanerSubtleSurface()
                }
                HStack(spacing: 10) {
                    Button("Deep Cleaning Explorer…", systemImage: "magnifyingglass.circle") {
                        showingDeepCleaning = true
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Agent Worktrees…", systemImage: "point.3.connected.trianglepath.dotted") { showingWorktrees = true }
                }
                SystemDiagnosisView(store: store, exploredLocation: $exploredLocation)
            }.padding(24)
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
    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text(SidebarSection.systemDiagnosis.title).font(.title2.bold())
                Text("Understand app data, developer resources, and protected system storage.").foregroundStyle(.secondary).font(.callout)
                if let date = store.scannedAt {
                    Text("Last scan: \(date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(store.isScanning ? "Cancel" : "Scan Mac", systemImage: store.isScanning ? "xmark.circle" : "arrow.clockwise", action: store.scan)
                .buttonStyle(.borderedProminent)
            Button("Export Report", systemImage: "square.and.arrow.up", action: store.exportReport)
                .disabled(store.scannedAt == nil || store.isScanning)
        }
    }
}

private struct SystemDiagnosisView: View {
    let store: SystemCareStore
    @Binding var exploredLocation: StorageLocation?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if store.totalBytes > 0 {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("\(ByteCountFormatter.cleanerString(from: store.freeBytes)) free").font(.title3.bold())
                        Spacer()
                        Text("\(ByteCountFormatter.cleanerString(from: store.totalBytes)) total").foregroundStyle(.secondary)
                    }
                    ProgressView(value: Double(max(0, store.totalBytes - store.freeBytes)), total: Double(store.totalBytes))
                    Text("Folder measurements can overlap. APFS clones, compressed files, mounted images, and purgeable storage can differ from physical disk usage. These rows are not a reclaimable-space total.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(16).cleanerSurface()
            }
            if store.measurements.isEmpty && !store.isScanning {
                ContentUnavailableView("Find what uses your disk", systemImage: "internaldrive", description: Text("Scan Mac to measure known storage locations and identify access gaps."))
            }
            ForEach(store.measurements.sorted { ($0.bytes ?? -1) > ($1.bytes ?? -1) }, id: \.rowID) { measurement in
                StorageMeasurementRow(measurement: measurement, exploredLocation: $exploredLocation)
            }
            if store.isScanning { ProgressView("Measuring storage…").frame(maxWidth: .infinity) }
        }
    }
}

private struct StorageMeasurementRow: View {
    let measurement: StorageMeasurement
    @Binding var exploredLocation: StorageLocation?
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(measurement.location.name).font(.headline)
                Text(measurement.location.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Text(measurement.location.explanation).font(.caption).foregroundStyle(.secondary)
                if let issue = measurement.issue {
                    Text("Size unknown · \(issue)").font(.caption).foregroundStyle(Color.cleanerWarning).lineLimit(3).help(issue).textSelection(.enabled)
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 8) {
                Text(measurement.bytes.map { ByteCountFormatter.cleanerString(from: $0) } ?? "Unknown")
                    .font(.callout.bold().monospacedDigit())
                Button("Explore…") { exploredLocation = measurement.location }
                Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: measurement.location.path)]) }
            }
        }.padding(16).cleanerSurface()
    }
}
