import Foundation
import LittleTidyCore

struct CleanupReportItem: Identifiable, Hashable {
    enum Status: String {
        case moved = "Moved to Trash"
        case deleted = "Permanently deleted"
        case skipped = "Skipped"
        /// Removed, but an app created it again right away.
        case cameBack = "Came back"
        case failed = "Failed"

        /// The file is still at its place.
        var isStillThere: Bool { self == .failed || self == .cameBack }
    }

    let id = UUID()
    let sourceURL: URL
    /// Where the item is in the Trash.
    let destinationURL: URL?
    let status: Status
    let message: String
    let reason: String
    let category: CleanupCategory?
    let bytes: Int64
    /// Kept so a retry still ties an app's data to the app.
    var owningAppURL: URL?
}
