import OSLog
import ServiceManagement

/// Versions up to 0.11.0 could install an administrator service. LittleTidy no
/// longer has one, so a service that is still registered is removed at launch.
/// The app keeps only the service's property list, which macOS needs to find
/// the registration. The program itself is gone, so nothing can run as root.
enum RetiredAdministratorService {
    private static let plistName = "com.federicotrevisani.LittleTidy.Helper.plist"

    static func removeAtLaunch(bundle: Bundle = .main) {
        // Builds without the property list never had the service.
        let plist = bundle.bundleURL.appendingPathComponent("Contents/Library/LaunchDaemons/\(plistName)")
        guard FileManager.default.fileExists(atPath: plist.path) else { return }
        Task.detached(priority: .utility) {
            let service = SMAppService.daemon(plistName: plistName)
            do {
                try await remove(status: service.status) { try await service.unregister() }
            } catch {
                // Tried again at the next launch.
                Logger(subsystem: "com.federicotrevisani.LittleTidy", category: "RetiredService")
                    .error("Could not remove the administrator service: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    static func remove(status: SMAppService.Status, unregister: () async throws -> Void) async throws {
        switch status {
        case .enabled, .requiresApproval: try await unregister()
        case .notRegistered, .notFound: return
        @unknown default: return
        }
    }
}
