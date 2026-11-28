import AppKit
import SwiftUI

@main
struct LittleTidyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("LittleTidy", id: "main") {
            ContentView()
                .frame(minWidth: 980, minHeight: 640)
        }
        .commands {
            CommandMenu("Tools") {
                Button("Clean Keyboard & Screen…") {
                    PhysicalCleaningController.shared.refreshPermissionStatus()
                    PhysicalCleaningController.shared.clearStatusMessages()
                    PhysicalCleaningController.shared.showSetupSheet = true
                }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(PhysicalCleaningController.shared.isActive)

                Button("Deep Cleaning Explorer…") {
                    NotificationCenter.default.post(name: .openDeepCleaningExplorer, object: nil)
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
        }
    }
}

import UserNotifications

extension Notification.Name {
    static let openDeepCleaningExplorer = Notification.Name("LittleTidy.openDeepCleaningExplorer")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let updaterManager = UpdaterManager.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        AppUninstallNotificationManager.shared.configureOnLaunch()
        updaterManager.start()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--verify-admin") {
            SystemCareVerification.run()
        }
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        PhysicalCleaningController.shared.stop(reason: .applicationTerminating)
    }
}
