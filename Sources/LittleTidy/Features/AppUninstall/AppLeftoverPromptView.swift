import AppKit
import LittleTidyCore
import SwiftUI

struct AppLeftoverPromptView: View {
    let event: AppUninstallEvent
    let onConfirmClean: ([RelatedAppData]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedURLs: Set<URL>

    init(
        event: AppUninstallEvent,
        onConfirmClean: @escaping ([RelatedAppData]) -> Void
    ) {
        self.event = event
        self.onConfirmClean = onConfirmClean
        _selectedURLs = State(initialValue: Set(event.leftovers.map(\.url)))
    }

    private var selectedBytes: Int64 {
        event.leftovers
            .filter { selectedURLs.contains($0.url) }
            .reduce(0) { $0 + $1.sizeBytes }
    }

    private var selectedLeftovers: [RelatedAppData] {
        event.leftovers.filter { selectedURLs.contains($0.url) }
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
                Text("\(selectedLeftovers.count) of \(event.leftovers.count) items selected")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Reclaimable: \(ByteCountFormatter.cleanerString(from: selectedBytes))")
                    .font(.headline)
                    .foregroundStyle(Color.cleanerSuccess)
            }

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(event.leftovers, id: \.rowID) { leftover in
                        LeftoverItemRow(
                            leftover: leftover,
                            selectedURLs: $selectedURLs,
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
                    onConfirmClean(selectedLeftovers)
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
    }
}

private extension Set {
    subscript(containsMember member: Element) -> Bool {
        get { contains(member) }
        set {
            if newValue {
                insert(member)
            } else {
                remove(member)
            }
        }
    }
}

private struct LeftoverItemRow: View {
    let leftover: RelatedAppData
    @Binding var selectedURLs: Set<URL>
    let showDivider: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Toggle("", isOn: $selectedURLs[containsMember: leftover.url])
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .controlSize(.regular)
                    .accessibilityLabel("Select \(leftover.kind)")

                Image(systemName: iconName(for: leftover.kind))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(leftover.kind)
                            .font(.subheadline.weight(.medium))
                        Text("· \(leftover.url.lastPathComponent)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(leftover.url.path(percentEncoded: false))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .layoutPriority(1)

                Spacer(minLength: 8)

                Text(ByteCountFormatter.cleanerString(from: leftover.sizeBytes))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([leftover.url])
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
