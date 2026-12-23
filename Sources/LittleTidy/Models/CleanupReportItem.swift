import Foundation
import LittleTidyCore

struct CleanupReportItem: Identifiable, Hashable {
    enum Status: String {
        case moved = "Moved to Trash"
        case deleted = "Permanently deleted"
        case skipped = "Skipped"
        case failed = "Failed"
    }

    let id = UUID()
    let sourceURL: URL
    let destinationURL: URL?
    let status: Status
    let message: String
    let reason: String
    let category: CleanupCategory?
    let bytes: Int64
    /// Kept so a retry still ties an app's data to the app.
    var owningAppURL: URL?
}
