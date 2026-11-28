import AppKit
import ApplicationServices
import Foundation

@MainActor
protocol SystemInputPermissionChecking: Sendable {
    func isGranted() -> Bool
    func requestWithPrompt() -> Bool
    func openPrivacySettings()
}

@MainActor
struct SystemInputPermissionChecker: SystemInputPermissionChecking {
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    func isGranted() -> Bool {
        if #available(macOS 27.3, *) {
            // On macOS 27.3+, plain AXIsProcessTrusted() returns true even if the user only
            // granted access to a single app. Explicitly query all-application trust for
            // System-Wide Lock.
            let options: [String: Any] = [
                kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications
            ]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        return AXIsProcessTrusted()
    }

    func requestWithPrompt() -> Bool {
        // Use the documented string literal key for kAXTrustedCheckOptionPrompt to stay clean
        // under Swift 6 strict concurrency.
        if #available(macOS 27.3, *) {
            let options: [String: Any] = [
                "AXTrustedCheckOptionPrompt": true,
                kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications
            ]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        let options: [String: Any] = ["AXTrustedCheckOptionPrompt": true]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    func openPrivacySettings() {
        NSWorkspace.shared.open(Self.settingsURL)
    }
}
