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
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                SmartCareTile(
                    symbol: "app.badge.checkmark",
                    tint: Color.cleanerWarningText,
                    fill: Color.cleanerWarning.opacity(0.16),
                    size: 42
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text("\(event.displayName) was uninstalled")
                        .font(.title2.weight(.semibold))
                    Text("\(event.bundleIdentifier)\(event.version.map { " · v\($0)" } ?? "")")
                        .font(.caption)
                        .foregroundStyle(Color.cleanerSecondaryText)
                    Text("Matched Library files can be reviewed and moved to the Trash.")
                        .font(.subheadline)
                        .foregroundStyle(Color.cleanerSecondaryText)
                }
            }

            HStack {
                Text("\(selectedLeftovers.count) of \(counted(event.leftovers.count, "item")) selected")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.cleanerSecondaryText)
                Spacer()
                Text(ByteCountFormatter.cleanerString(from: selectedBytes))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(Color.cleanerSuccessText)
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
                .cleanerSurface()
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
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Color.cleanerSecondaryText)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minWidth: 68, alignment: .trailing)

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Reveal in Finder")
                .accessibilityLabel("Reveal \(url.lastPathComponent) in Finder")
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
