import AppKit
import LittleTidyCore
import SwiftUI

struct AppLeftoverPromptView: View {
    let event: AppUninstallEvent
    let store: ScanReviewStore

    @Environment(\.dismiss) private var dismiss
    @State private var deselectedURLs: Set<URL> = []

    private var selectedBytes: Int64 {
        event.leftovers
            .filter { !deselectedURLs.contains($0.url) }
            .reduce(0) { $0 + $1.sizeBytes }
    }

    private var selectedLeftovers: [RelatedAppData] {
        event.leftovers.filter { !deselectedURLs.contains($0.url) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: "app.badge.checkmark")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.cleanerWarning)
                    .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 4) {
                    Text("\(event.displayName) was uninstalled")
                        .font(.title2.weight(.bold))
                    Text("Bundle ID: \(event.bundleIdentifier)\(event.version.map { " · v\($0)" } ?? "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Leftover files associated with this application were found in Library. You can review and move them to Trash.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
            }
            .padding(14)
            .cleanerSurface()

            HStack {
                Text("\(selectedLeftovers.count) of \(counted(event.leftovers.count, "item")) selected")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Reclaimable: \(ByteCountFormatter.cleanerString(from: selectedBytes))")
                    .font(.headline)
                    .foregroundStyle(Color.cleanerSuccess)
            }

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(event.leftovers, id: \.rowID) { leftover in
                        LeftoverItemRow(
                            kind: leftover.kind,
                            url: leftover.url,
                            sizeBytes: leftover.sizeBytes,
                            deselectedURLs: $deselectedURLs,
                            showDivider: leftover != event.leftovers.last
                        )
                    }
                }
                .cleanerSubtleSurface()
            }
            .frame(maxHeight: 280)

            HStack {
                Button("Keep All") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button {
                    store.executeLeftoverCleanup(for: event, selectedLeftovers: selectedLeftovers)
                    dismiss()
                } label: {
                    Label("Move \(ByteCountFormatter.cleanerString(from: selectedBytes)) to Trash", systemImage: "trash")
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedLeftovers.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(minWidth: 540, maxWidth: 620)
        .onChange(of: event.id) { _, _ in
            deselectedURLs = []
        }
    }
}

private extension Set {
    subscript(excludesMember member: Element) -> Bool {
        get { !contains(member) }
        set {
            if newValue {
                remove(member)
            } else {
                insert(member)
            }
        }
    }
}

private struct LeftoverItemRow: View {
    let kind: String
    let url: URL
    let sizeBytes: Int64
    @Binding var deselectedURLs: Set<URL>
    let showDivider: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Toggle("", isOn: $deselectedURLs[excludesMember: url])
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .controlSize(.regular)
                    .accessibilityLabel("Select \(kind)")

                Image(systemName: iconName(for: kind))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(kind)
                            .font(.subheadline.weight(.medium))
                        Text("· \(url.lastPathComponent)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(url.path(percentEncoded: false))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .layoutPriority(1)

                Spacer(minLength: 8)

                Text(ByteCountFormatter.cleanerString(from: sizeBytes))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Reveal in Finder")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            if showDivider {
                Divider().padding(.leading, 38)
            }
        }
    }

    private func iconName(for kind: String) -> String {
        switch kind {
        case "Application Support": return "folder.badge.gearshape"
        case "Caches": return "shippingbox"
        case "Container": return "shippingbox.fill"
        case "Preferences": return "gearshape"
        case "Saved state": return "clock.arrow.circlepath"
        case "Logs": return "doc.text"
        case "Launch agent": return "bolt.fill"
        default: return "folder"
        }
    }
}
