import AppKit
import ApplicationServices
import Darwin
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
        if #available(macOS 27.3, *),
           let targetKey = Self.loadCFStringConstant("kAXTrustedCheckOptionTargetBundleIdentifier"),
           let allAppsValue = Self.loadCFStringConstant("kAXTrustedCheckTargetAllApplications") {
            // On macOS 27.3+, plain AXIsProcessTrusted() returns true even if the user only
            // granted access to a single app. Explicitly query all-application trust for
            // System-Wide Lock. Look up the exported constants dynamically so Xcode 26.x SDK
            // builds compile cleanly while still enforcing all-app trust on macOS 27.3+.
            let options: [String: Any] = [targetKey: allAppsValue]
            return AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        return AXIsProcessTrusted()
    }

    func requestWithPrompt() -> Bool {
        // Use the documented string literal key for kAXTrustedCheckOptionPrompt to stay clean
        // under Swift 6 strict concurrency.
        var options: [String: Any] = ["AXTrustedCheckOptionPrompt": true]
        if #available(macOS 27.3, *),
           let targetKey = Self.loadCFStringConstant("kAXTrustedCheckOptionTargetBundleIdentifier"),
           let allAppsValue = Self.loadCFStringConstant("kAXTrustedCheckTargetAllApplications") {
            options[targetKey] = allAppsValue
        }
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    func openPrivacySettings() {
        NSWorkspace.shared.open(Self.settingsURL)
    }

    private static func loadCFStringConstant(_ symbol: String) -> String? {
        guard let handle = dlopen(nil, RTLD_NOW) else { return nil }
        defer { dlclose(handle) }
        guard let rawPointer = dlsym(handle, symbol) else { return nil }
        guard let unmanaged = rawPointer.assumingMemoryBound(to: Unmanaged<CFString>?.self).pointee else {
            return nil
        }
        return unmanaged.takeUnretainedValue() as String
    }
}
