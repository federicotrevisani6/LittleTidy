import AppKit
import Foundation
import LittleTidyCore
import UserNotifications

enum NotificationDiagnosticSeverity: Equatable, Sendable {
    case healthy
    case warning
    case error
}

struct NotificationCheckItem: Identifiable, Equatable, Sendable {
    let rowID: UUID
    let id: String
    let title: String
    let value: String
    let severity: NotificationDiagnosticSeverity

    init(id: String, title: String, value: String, severity: NotificationDiagnosticSeverity) {
        self.rowID = StableRowID.uuid(for: id)
        self.id = id
        self.title = title
        self.value = value
        self.severity = severity
    }
}

struct NotificationDiagnosticReport: Equatable, Sendable {
    let severity: NotificationDiagnosticSeverity
    let headline: String
    let detail: String
    let canShowBanners: Bool
    let isAuthorized: Bool
    let authorizationStatus: UNAuthorizationStatus
    let checks: [NotificationCheckItem]

    static func evaluate(
        isAppBundle: Bool,
        bundleIdentifier: String?,
        authorizationStatus: UNAuthorizationStatus,
        alertSetting: UNNotificationSetting,
        alertStyle: UNAlertStyle,
        notificationCenterSetting: UNNotificationSetting,
        soundSetting: UNNotificationSetting,
        trashAccessStatus: FolderAccessStatus,
        trashWatcherEnabled: Bool
    ) -> NotificationDiagnosticReport {
        var checks: [NotificationCheckItem] = []

        checks.append(NotificationCheckItem(
            id: "bundle",
            title: "App Bundle",
            value: isAppBundle ? (bundleIdentifier ?? "LittleTidy.app") : "Running outside .app bundle",
            severity: isAppBundle ? .healthy : .error
        ))

        let authLabel: String
        let authSeverity: NotificationDiagnosticSeverity
        switch authorizationStatus {
        case .authorized:
            authLabel = "Authorized"
            authSeverity = .healthy
        case .provisional:
            authLabel = "Provisional (quiet)"
            authSeverity = .warning
        case .denied:
            authLabel = "Denied in System Settings"
            authSeverity = .error
        case .notDetermined:
            authLabel = "Not requested yet"
            authSeverity = .warning
        @unknown default:
            authLabel = "Unknown"
            authSeverity = .warning
        }
        checks.append(NotificationCheckItem(
            id: "authorization",
            title: "macOS Permission",
            value: authLabel,
            severity: authSeverity
        ))

        let styleLabel: String
        let styleSeverity: NotificationDiagnosticSeverity
        switch alertStyle {
        case .banner:
            styleLabel = "Banners (temporary)"
            styleSeverity = .healthy
        case .alert:
            styleLabel = "Alerts (persistent)"
            styleSeverity = .healthy
        case .none:
            styleLabel = "None (banners hidden)"
            styleSeverity = authorizationStatus == .authorized ? .error : .warning
        @unknown default:
            styleLabel = "Unknown"
            styleSeverity = .warning
        }
        checks.append(NotificationCheckItem(
            id: "alertStyle",
            title: "Banner Style",
            value: styleLabel,
            severity: styleSeverity
        ))

        checks.append(NotificationCheckItem(
            id: "alertSetting",
            title: "Show on Screen",
            value: Self.settingLabel(alertSetting),
            severity: alertSetting == .enabled ? .healthy : (authorizationStatus == .authorized ? .error : .warning)
        ))

        checks.append(NotificationCheckItem(
            id: "notificationCenter",
            title: "Notification Center",
            value: Self.settingLabel(notificationCenterSetting),
            severity: notificationCenterSetting == .enabled ? .healthy : .warning
        ))

        checks.append(NotificationCheckItem(
            id: "sound",
            title: "Sound",
            value: Self.settingLabel(soundSetting),
            severity: soundSetting == .enabled ? .healthy : .warning
        ))

        let trashValue: String
        let trashSeverity: NotificationDiagnosticSeverity
        if !trashWatcherEnabled {
            trashValue = "Watcher paused"
            trashSeverity = .warning
        } else {
            switch trashAccessStatus {
            case .allowed:
                trashValue = "Watching ~/.Trash"
                trashSeverity = .healthy
            case .denied, .unknown:
                trashValue = "~/.Trash access denied"
                trashSeverity = .error
            case .notPresent:
                trashValue = "~/.Trash not found"
                trashSeverity = .warning
            }
        }
        checks.append(NotificationCheckItem(
            id: "trashWatcher",
            title: "Trash Monitor",
            value: trashValue,
            severity: trashSeverity
        ))

        let isAuthorized = authorizationStatus == .authorized || authorizationStatus == .provisional
        let canShowBanners = isAppBundle
            && isAuthorized
            && alertSetting == .enabled
            && alertStyle != .none

        let severity: NotificationDiagnosticSeverity
        let headline: String
        let detail: String

        if !isAppBundle {
            severity = .error
            headline = "Notifications unavailable in unbundled build"
            detail = "macOS only delivers notifications for signed .app bundles. Launch LittleTidy.app (for example via ./script/build_and_run.sh)."
        } else if authorizationStatus == .denied {
            severity = .error
            headline = "Notifications are blocked in macOS Settings"
            detail = "Open System Settings → Notifications → LittleTidy and turn on Allow Notifications with Banners or Alerts."
        } else if authorizationStatus == .notDetermined {
            severity = .warning
            headline = "Notification permission has not been granted yet"
            detail = "Click Enable Notifications below to approve alerts for uninstalled apps."
        } else if alertStyle == .none || alertSetting != .enabled {
            severity = .error
            headline = "Authorized, but on-screen banners are turned off"
            detail = "macOS accepted the permission, but LittleTidy's alert style is set to None. Open System Settings → Notifications → LittleTidy and pick Banners or Alerts."
        } else if trashWatcherEnabled && (trashAccessStatus == .denied || trashAccessStatus == .unknown) {
            severity = .warning
            headline = "Notifications work, but Trash monitoring needs access"
            detail = "LittleTidy cannot inspect ~/.Trash to detect uninstalled apps until you grant access to ~/.Trash under Full Disk Access."
        } else {
            severity = .healthy
            headline = "Notifications are ready"
            detail = "Banners are enabled. If a test banner still does not appear, check macOS Focus / Do Not Disturb."
        }

        return NotificationDiagnosticReport(
            severity: severity,
            headline: headline,
            detail: detail,
            canShowBanners: canShowBanners,
            isAuthorized: isAuthorized,
            authorizationStatus: authorizationStatus,
            checks: checks
        )
    }

    private static func settingLabel(_ setting: UNNotificationSetting) -> String {
        switch setting {
        case .enabled: "Enabled"
        case .disabled: "Disabled"
        case .notSupported: "Not supported"
        @unknown default: "Unknown"
        }
    }
}

enum NotificationDeliveryOutcome: Equatable, Sendable {
    case deliveredBanner
    case deliveredWithoutBanner(reason: String)
    case blocked(reason: String)
    case failed(reason: String)
}

@MainActor
final class AppUninstallNotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AppUninstallNotificationManager()

    nonisolated static let categoryIdentifier = "LITTLE_TIDY_APP_UNINSTALL"
    nonisolated static let cleanActionIdentifier = "CLEAN_LEFTOVERS_ACTION"
    nonisolated static let ignoreActionIdentifier = "IGNORE_ACTION"

    var onOpenLeftoverReview: ((String) -> Void)?

    private var isRunningInsideAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app" && Bundle.main.bundleIdentifier != nil
    }

    private override init() {
        super.init()
        if isRunningInsideAppBundle {
            setupNotificationCategories()
        }
    }

    func configureOnLaunch() {
        guard isRunningInsideAppBundle else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        setupNotificationCategories()
    }

    func diagnose(
        trashAccessStatus: FolderAccessStatus,
        trashWatcherEnabled: Bool
    ) async -> NotificationDiagnosticReport {
        guard isRunningInsideAppBundle else {
            return NotificationDiagnosticReport.evaluate(
                isAppBundle: false,
                bundleIdentifier: Bundle.main.bundleIdentifier,
                authorizationStatus: .notDetermined,
                alertSetting: .notSupported,
                alertStyle: .none,
                notificationCenterSetting: .notSupported,
                soundSetting: .notSupported,
                trashAccessStatus: trashAccessStatus,
                trashWatcherEnabled: trashWatcherEnabled
            )
        }

        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return NotificationDiagnosticReport.evaluate(
            isAppBundle: true,
            bundleIdentifier: Bundle.main.bundleIdentifier,
            authorizationStatus: settings.authorizationStatus,
            alertSetting: settings.alertSetting,
            alertStyle: settings.alertStyle,
            notificationCenterSetting: settings.notificationCenterSetting,
            soundSetting: settings.soundSetting,
            trashAccessStatus: trashAccessStatus,
            trashWatcherEnabled: trashWatcherEnabled
        )
    }

    func requestAuthorizationIfNeeded(completion: (@Sendable (Bool) -> Void)? = nil) {
        guard isRunningInsideAppBundle else {
            completion?(false)
            return
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        setupNotificationCategories()
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            if let error {
                print("Notification permission error: \(error.localizedDescription)")
            }
            completion?(granted)
        }
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        guard isRunningInsideAppBundle else { return false }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        setupNotificationCategories()
        do {
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            return false
        }
    }

    func openNotificationSettings() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.federicotrevisani.LittleTidy"
        let targetedURLs = [
            URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleID)"),
            URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension"),
            URL(string: "x-apple.systempreferences:com.apple.preference.notifications")
        ].compactMap { $0 }

        for url in targetedURLs {
            if NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    private func setupNotificationCategories() {
        let cleanAction = UNNotificationAction(
            identifier: Self.cleanActionIdentifier,
            title: "Clean Leftovers",
            options: [.foreground]
        )
        let ignoreAction = UNNotificationAction(
            identifier: Self.ignoreActionIdentifier,
            title: "Ignore",
            options: [.destructive]
        )

        let category = UNNotificationCategory(
            identifier: Self.categoryIdentifier,
            actions: [cleanAction, ignoreAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )

        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    func postNotification(for event: AppUninstallEvent) {
        guard isRunningInsideAppBundle, event.totalLeftoverBytes > 0 else { return }

        let content = UNMutableNotificationContent()
        content.title = "\(event.displayName) moved to Trash"
        let formattedSize = ByteCountFormatter.cleanerString(from: event.totalLeftoverBytes)
        content.body = "Found \(formattedSize) of leftover files in ~/Library. Review and clean them?"
        content.sound = .default
        content.categoryIdentifier = Self.categoryIdentifier
        content.userInfo = ["bundleIdentifier": event.bundleIdentifier]

        // Unique identifier ensures repeated uninstalls always display a fresh banner instead of
        // silently updating an older Notification Center entry.
        let request = UNNotificationRequest(
            identifier: "uninstall-\(event.bundleIdentifier)-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        Task {
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
                return
            }
            try? await center.add(request)
        }
    }

    func postTestNotificationWithDiagnostics() async -> NotificationDeliveryOutcome {
        guard isRunningInsideAppBundle else {
            return .blocked(reason: "Launch LittleTidy.app (signed app bundle) to receive macOS notifications.")
        }

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        setupNotificationCategories()

        var settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            let granted = await requestAuthorization()
            if !granted {
                return .blocked(reason: "Notification permission was not granted.")
            }
            settings = await center.notificationSettings()
        }

        if settings.authorizationStatus == .denied {
            return .blocked(reason: "Notifications are disabled for LittleTidy in System Settings → Notifications.")
        }

        let content = UNMutableNotificationContent()
        content.title = "LittleTidy"
        content.subtitle = "Notifications are working"
        content.body = "You will be alerted when an uninstalled app leaves files behind in ~/Library."
        content.sound = .default
        content.categoryIdentifier = Self.categoryIdentifier
        content.userInfo = ["isTest": true]

        // A short non-nil trigger avoids edge cases where foreground immediate requests are coalesced.
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.25, repeats: false)
        let request = UNNotificationRequest(
            identifier: "test-notification-\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )

        do {
            try await center.add(request)
            if settings.alertStyle == .none || settings.alertSetting != .enabled {
                return .deliveredWithoutBanner(
                    reason: "Scheduled, but macOS banner style for LittleTidy is set to None. Switch it to Banners or Alerts in System Settings → Notifications."
                )
            }
            return .deliveredBanner
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if userInfo["isTest"] as? Bool == true {
            completionHandler()
            return
        }

        guard let bundleID = userInfo["bundleIdentifier"] as? String else {
            completionHandler()
            return
        }

        if response.actionIdentifier == Self.cleanActionIdentifier ||
           response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            Task { @MainActor in
                NSApp.activate(ignoringOtherApps: true)
                self.onOpenLeftoverReview?(bundleID)
            }
        }

        completionHandler()
    }
}
