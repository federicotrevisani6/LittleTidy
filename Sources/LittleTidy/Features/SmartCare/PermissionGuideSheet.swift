import AppKit
import LittleTidyCore
import SwiftUI

/// Explains what each macOS permission unlocks and takes the person to the
/// right Settings pane with one click. Nothing here is required: without a
/// permission the affected cards say "Needs access" and the rest works.
struct PermissionGuideSheet: View {
    let store: ScanReviewStore

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                SmartCareTile(symbol: "lock.open", tint: Color.accentColor, fill: Color.accentColor.opacity(0.14), size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("What LittleTidy can read").font(.title2.weight(.semibold))
                    Text("None of this is required. Without access to a folder, only the matching card says \"Needs access\".")
                        .font(.callout)
                        .foregroundStyle(Color.cleanerSecondaryText)
                }
            }

            ForEach(store.permissionItems) { item in
                PermissionGuideItemPanel(item: item, store: store)
            }

            Label("LittleTidy reads these locations on this Mac only. Nothing is sent anywhere.", systemImage: "lock")
                .font(.subheadline)
                .foregroundStyle(Color.cleanerSecondaryText)

            HStack {
                Spacer()
                if store.permissionItems.contains(where: { $0.state != .confirmed }) {
                    Button("Not Now") { store.dismissPermissionGuide() }.keyboardShortcut(.cancelAction)
                    Button("Done") { store.dismissPermissionGuide() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") { store.dismissPermissionGuide() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 540)
        .onAppear {
            store.recheckPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            store.recheckPermissions()
        }
    }
}

private struct PermissionGuideItemPanel: View {
    let item: PermissionItem
    let store: ScanReviewStore

    var body: some View {
        SmartCarePanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(item.kind.title).font(.headline)
                    Spacer()
                    PermissionStateChip(state: item.state)
                }
                Text(item.kind.unlocks)
                    .font(.callout)
                    .foregroundStyle(Color.cleanerSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                if !item.areaStatuses.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(item.areaStatuses) { areaStatus in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(areaStatus.area.title)
                                        .font(.subheadline.weight(.medium))
                                    Text(areaStatus.area.displayPath)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(Color.cleanerSecondaryText)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer(minLength: 8)
                                PermissionFolderChip(status: areaStatus.status)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .padding(.top, 2)
                }

                if item.state != .confirmed {
                    Button("Open System Settings…") { FullDiskAccess.openPrivacySettings() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    if let hint = FullDiskAccess.settingsHint {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct PermissionStateChip: View {
    let state: PermissionState

    private var tint: Color {
        switch state {
        case .confirmed: Color.cleanerSuccessText
        case .partial: Color.accentColor
        case .notConfirmed: Color.cleanerWarningText
        }
    }

    private var fill: Color {
        switch state {
        case .confirmed: Color.cleanerSuccess
        case .partial: Color.accentColor
        case .notConfirmed: Color.cleanerWarning
        }
    }

    var body: some View {
        SmartCareChip(text: state.label, tint: tint, fill: fill)
    }
}

private struct PermissionFolderChip: View {
    let status: FolderAccessStatus

    private var tint: Color {
        switch status {
        case .allowed: Color.cleanerSuccessText
        case .denied, .unknown: Color.cleanerWarningText
        case .notPresent: Color.cleanerSecondaryText
        }
    }

    private var fill: Color {
        switch status {
        case .allowed: Color.cleanerSuccess
        case .denied, .unknown: Color.cleanerWarning
        case .notPresent: Color.secondary
        }
    }

    var body: some View {
        SmartCareChip(text: status.label, tint: tint, fill: fill)
    }
}
