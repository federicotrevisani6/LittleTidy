import Foundation

/// Tells an update from an uninstall: an updater moves the old copy to the
/// Trash and puts the new one in its place, so the app is still installed.
public struct InstalledAppCheck: Sendable {
    /// Copies of an app the system knows about, anywhere on the Mac.
    public typealias RegisteredApps = @Sendable (_ bundleIdentifier: String) -> [URL]

    private let folders: [URL]
    private let registeredApps: RegisteredApps

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        registeredApps: @escaping RegisteredApps = { _ in [] }
    ) {
        self.folders = OrphanLeftoverAnalyzer(home: home).checkedRoots
        self.registeredApps = registeredApps
    }

    public func isInstalled(_ bundleIdentifier: String) -> Bool {
        let id = bundleIdentifier.lowercased()
        let registered = registeredApps(bundleIdentifier).filter { !Self.isInTrash($0) }
        if registered.contains(where: { OrphanLeftoverAnalyzer.bundleIDs(ofApp: $0).contains(id) }) { return true }
        return folders.contains { OrphanLeftoverAnalyzer.bundleIDs(inAppsOf: $0).contains(id) }
    }

    public static func isInTrash(_ url: URL) -> Bool {
        url.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }
}
