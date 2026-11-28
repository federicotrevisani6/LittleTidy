import Foundation
import LittleTidyCore
import Testing
import UserNotifications
@testable import LittleTidy

@Suite("NotificationDiagnostics")
struct NotificationDiagnosticsTests {
    @Test("Flags authorized apps whose macOS banner style is set to None")
    func detectsSilentNoneAlertStyle() {
        let report = NotificationDiagnosticReport.evaluate(
            isAppBundle: true,
            bundleIdentifier: "com.federicotrevisani.LittleTidy",
            authorizationStatus: .authorized,
            alertSetting: .enabled,
            alertStyle: .none,
            notificationCenterSetting: .enabled,
            soundSetting: .enabled,
            trashAccessStatus: .allowed,
            trashWatcherEnabled: true
        )

        #expect(report.severity == .error)
        #expect(report.isAuthorized == true)
        #expect(report.canShowBanners == false)
        #expect(report.headline.contains("banners are turned off"))
    }

    @Test("Flags unbundled CLI launches where macOS cannot deliver notifications")
    func detectsUnbundledExecutable() {
        let report = NotificationDiagnosticReport.evaluate(
            isAppBundle: false,
            bundleIdentifier: nil,
            authorizationStatus: .notDetermined,
            alertSetting: .notSupported,
            alertStyle: .none,
            notificationCenterSetting: .notSupported,
            soundSetting: .notSupported,
            trashAccessStatus: .allowed,
            trashWatcherEnabled: true
        )

        #expect(report.severity == .error)
        #expect(report.canShowBanners == false)
        #expect(report.checks.first { $0.id == "bundle" }?.severity == .error)
    }

    @Test("Warns when notifications are healthy but Trash access is denied for App Uninstaller")
    func warnsWhenTrashMonitorLacksAccess() {
        let report = NotificationDiagnosticReport.evaluate(
            isAppBundle: true,
            bundleIdentifier: "com.federicotrevisani.LittleTidy",
            authorizationStatus: .authorized,
            alertSetting: .enabled,
            alertStyle: .banner,
            notificationCenterSetting: .enabled,
            soundSetting: .enabled,
            trashAccessStatus: .denied,
            trashWatcherEnabled: true
        )

        #expect(report.severity == .warning)
        #expect(report.canShowBanners == true)
        #expect(report.headline.contains("Trash monitoring needs access"))
        #expect(report.checks.first { $0.id == "trashWatcher" }?.severity == .error)
    }

    @Test("Reports healthy when bundle, authorization, banners, and Trash access are all active")
    func reportsHealthyState() {
        let report = NotificationDiagnosticReport.evaluate(
            isAppBundle: true,
            bundleIdentifier: "com.federicotrevisani.LittleTidy",
            authorizationStatus: .authorized,
            alertSetting: .enabled,
            alertStyle: .banner,
            notificationCenterSetting: .enabled,
            soundSetting: .enabled,
            trashAccessStatus: .allowed,
            trashWatcherEnabled: true
        )

        #expect(report.severity == .healthy)
        #expect(report.canShowBanners == true)
        #expect(report.checks.allSatisfy { $0.severity == .healthy })
    }

    @Test("Reports denied authorization clearly")
    func detectsDeniedAuthorization() {
        let report = NotificationDiagnosticReport.evaluate(
            isAppBundle: true,
            bundleIdentifier: "com.federicotrevisani.LittleTidy",
            authorizationStatus: .denied,
            alertSetting: .disabled,
            alertStyle: .none,
            notificationCenterSetting: .disabled,
            soundSetting: .disabled,
            trashAccessStatus: .allowed,
            trashWatcherEnabled: true
        )

        #expect(report.severity == .error)
        #expect(report.isAuthorized == false)
        #expect(report.canShowBanners == false)
        #expect(report.headline.contains("blocked"))
    }
}
