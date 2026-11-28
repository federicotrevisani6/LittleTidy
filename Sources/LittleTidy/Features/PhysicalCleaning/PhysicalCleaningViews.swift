import AppKit
import LittleTidyCore
import SwiftUI

struct PhysicalCleaningCard: View {
    let controller: PhysicalCleaningController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                SmartCareTile(
                    symbol: "keyboard",
                    tint: Color.accentColor,
                    fill: Color.accentColor.opacity(0.14),
                    size: 36
                )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Clean Keyboard & Screen")
                            .font(.headline)
                        SmartCareChip(
                            text: "No Admin Needed",
                            tint: Color.cleanerSuccessText,
                            fill: Color.cleanerSuccess
                        )
                    }
                    Text("Turn all displays black and lock keyboard input while wiping dust and fingerprints. Press Esc 5× or wait for the safety timer to unlock.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 12)

                Button("Start Cleaning Mode…") {
                    controller.refreshPermissionStatus()
                    controller.clearStatusMessages()
                    controller.showSetupSheet = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(controller.isActive)
            }

            if let reason = controller.lastEndReason {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(Color.cleanerSuccess)
                    Text(reason.userSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Dismiss") {
                        controller.clearStatusMessages()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .cleanerSubtleSurface()
            }
        }
        .padding(16)
        .cleanerSurface()
    }
}

struct PhysicalCleaningSetupSheet: View {
    @Bindable var controller: PhysicalCleaningController

    private var canStartWithCurrentSelection: Bool {
        if controller.configuration.lockMode.requiresSystemInputPermission {
            return controller.hasSystemInputPermission
        }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PhysicalCleaningSetupHeader()

            PhysicalCleaningOptionsPanel(controller: controller)

            if controller.configuration.lockMode.requiresSystemInputPermission {
                PhysicalCleaningPermissionPanel(controller: controller)
            }

            PhysicalCleaningSafetyPanel(configuration: controller.configuration)

            if let error = controller.lastError {
                PhysicalCleaningErrorPanel(error: error, controller: controller)
            }

            PhysicalCleaningSetupFooter(
                canStart: canStartWithCurrentSelection,
                controller: controller
            )
        }
        .padding(24)
        .frame(width: 540)
        .onAppear {
            controller.refreshPermissionStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refreshPermissionStatus()
        }
    }
}

private struct PhysicalCleaningSetupHeader: View {
    var body: some View {
        HStack(spacing: 12) {
            SmartCareTile(
                symbol: "sparkles.rectangle.stack",
                tint: Color.accentColor,
                fill: Color.accentColor.opacity(0.14),
                size: 44
            )
            VStack(alignment: .leading, spacing: 2) {
                Text("Clean Keyboard & Screen")
                    .font(.title2.weight(.semibold))
                Text("Lock input and black out displays so you can clean your Mac safely.")
                    .font(.callout)
                    .foregroundStyle(Color.cleanerSecondaryText)
            }
        }
    }
}

private struct PhysicalCleaningOptionsPanel: View {
    @Bindable var controller: PhysicalCleaningController

    private var lockModeDetail: String {
        switch controller.configuration.lockMode {
        case .standard:
            return "Blocks typing and app switching with zero extra macOS permissions. Hardware media/brightness keys and Spotlight remain handled by macOS, and cleaning mode ends immediately if another system window takes focus."
        case .systemWide:
            return "Also blocks media, volume, brightness keys and Spotlight using a macOS event tap. Requires input control permission (Accessibility, or System & App Protection Override on macOS 27.3+)."
        }
    }

    var body: some View {
        SmartCarePanel {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Black out all connected displays", isOn: $controller.configuration.blackoutScreens)
                Text("Shows a pure black screen on every display so dust and smudges stand out without locking macOS.")
                    .font(.caption)
                    .foregroundStyle(Color.cleanerSecondaryText)
                    .padding(.leading, 20)

                Divider()

                Toggle("Also lock trackpad and mouse", isOn: $controller.configuration.lockTrackpad)
                Text("Hides the pointer and ignores clicks and gestures while wiping the trackpad.")
                    .font(.caption)
                    .foregroundStyle(Color.cleanerSecondaryText)
                    .padding(.leading, 20)

                Divider()

                HStack {
                    Text("Safety auto-unlock timer")
                        .font(.callout.weight(.medium))
                    Spacer()
                    Picker("Safety auto-unlock timer", selection: $controller.configuration.timeoutSeconds) {
                        ForEach(PhysicalCleaningConfiguration.supportedTimeoutSeconds, id: \.self) { seconds in
                            Text("\(seconds / 60) min").tag(seconds)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Input blocking level")
                        .font(.callout.weight(.medium))

                    Picker("Input blocking level", selection: $controller.configuration.lockMode) {
                        ForEach(PhysicalCleaningLockMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.radioGroup)

                    Text(lockModeDetail)
                        .font(.caption)
                        .foregroundStyle(Color.cleanerSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct PhysicalCleaningPermissionPanel: View {
    let controller: PhysicalCleaningController

    var body: some View {
        SmartCarePanel(
            edge: controller.hasSystemInputPermission ? Color.cleanerSuccess.opacity(0.6) : Color.cleanerWarning.opacity(0.8),
            tint: controller.hasSystemInputPermission ? Color.cleanerSuccess : Color.cleanerWarning
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("macOS Input Control Permission")
                        .font(.headline)
                    Spacer()
                    if controller.hasSystemInputPermission {
                        SmartCareChip(text: "Allowed", tint: Color.cleanerSuccessText, fill: Color.cleanerSuccess)
                    } else {
                        SmartCareChip(text: "Permission needed", tint: Color.cleanerWarningText, fill: Color.cleanerWarning)
                    }
                }

                Text("LittleTidy never logs or stores keystrokes. On macOS 27.3+, this setting may appear under Privacy & Security → System & App Protection Override or Accessibility. If you prefer not to grant it, switch to Standard Lock above.")
                    .font(.caption)
                    .foregroundStyle(Color.cleanerSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                if !controller.hasSystemInputPermission {
                    HStack(spacing: 8) {
                        Button("Request Permission") {
                            controller.requestSystemInputPermission()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("Open System Settings…") {
                            controller.openSystemInputPrivacySettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
    }
}

private struct PhysicalCleaningSafetyPanel: View {
    let configuration: PhysicalCleaningConfiguration

    var body: some View {
        SmartCarePanel {
            VStack(alignment: .leading, spacing: 6) {
                Label("How to unlock", systemImage: "lock.open")
                    .font(.subheadline.weight(.semibold))

                Text("• Press Esc \(configuration.unlockEscapeTapCount) times in a row within \(Int(configuration.unlockEscapeWindowSeconds)) seconds.")
                    .font(.caption)
                    .foregroundStyle(Color.cleanerSecondaryText)

                if !configuration.lockTrackpad {
                    Text("• Or press and hold the “Hold to Unlock” button at the bottom of the screen for 1.5 seconds.")
                        .font(.caption)
                        .foregroundStyle(Color.cleanerSecondaryText)
                }

                Text("• Automatically unlocks after \(configuration.timeoutSeconds / 60) minute\(configuration.timeoutSeconds == 60 ? "" : "s"), or if your Mac sleeps or locks.")
                    .font(.caption)
                    .foregroundStyle(Color.cleanerSecondaryText)

                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.cleanerWarning)
                        .padding(.top, 1)
                    Text("The Touch ID / Power button is handled in hardware and cannot be disabled by macOS apps. Avoid pressing it while wiping.")
                        .font(.caption)
                        .foregroundStyle(Color.cleanerSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            }
        }
    }
}

private struct PhysicalCleaningErrorPanel: View {
    let error: PhysicalCleaningStartError
    let controller: PhysicalCleaningController

    var body: some View {
        SmartCarePanel(edge: Color.cleanerDanger.opacity(0.7), tint: Color.cleanerDanger) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Could not start System-Wide Lock", systemImage: "exclamationmark.octagon.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.cleanerDanger)
                Text(error.localizedDescription)
                    .font(.caption)
                    .foregroundStyle(Color.cleanerSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Start with Standard Lock Instead") {
                    _ = controller.startWithStandardFallback()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}

private struct PhysicalCleaningSetupFooter: View {
    let canStart: Bool
    let controller: PhysicalCleaningController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack {
            Spacer()
            Button("Cancel") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button("Start Cleaning Mode") {
                _ = controller.start()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!canStart)
        }
    }
}
