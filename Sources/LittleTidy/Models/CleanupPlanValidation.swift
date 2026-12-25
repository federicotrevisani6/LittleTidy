import Foundation
import LittleTidyCore

struct CleanupPlanValidation: Equatable {
    enum State {
        case checking
        case noSelection
        case ready
        case blocked
    }

    let state: State
    let title: String
    let detail: String
    let warnings: [String]

    var canMoveToTrash: Bool {
        state == .ready
    }
}

/// A snapshot of the selection. The view uses it as a task identity, so the
/// disk is checked again only when something here changes.
struct CleanupPlanRequest: Equatable, Sendable {
    let isScanning: Bool
    let isCleaning: Bool
    let urls: [URL]
    let approvedRoots: [URL]
    let hasSelection: Bool
    let warnings: [String]

    /// The answer when it does not depend on the disk.
    var immediateValidation: CleanupPlanValidation? {
        if isScanning {
            return CleanupPlanValidation(
                state: .blocked,
                title: "Scan in progress",
                detail: "Wait for the current scan to finish before building a cleanup plan.",
                warnings: []
            )
        }
        if isCleaning {
            return CleanupPlanValidation(
                state: .blocked,
                title: "Cleanup in progress",
                detail: "Wait for the current cleanup operation to finish.",
                warnings: []
            )
        }
        guard hasSelection else {
            return CleanupPlanValidation(
                state: .noSelection,
                title: "No items selected",
                detail: "Select duplicates, large files, or unused apps to build a cleanup plan.",
                warnings: []
            )
        }
        return nil
    }

    /// Looks at every selected file, so it runs off the main thread. Nil when cancelled.
    @concurrent
    func validate() async -> CleanupPlanValidation? {
        if let immediateValidation { return immediateValidation }

        var missingCount = 0
        for url in urls {
            if Task.isCancelled { return nil }
            if !FileManager.default.fileExists(atPath: url.path) { missingCount += 1 }
        }
        var warnings = warnings
        if missingCount > 0 {
            warnings.append("\(missingCount) selected entries are already missing and will be skipped.")
        }

        do {
            let plan = try TrashPlanBuilder().buildPlan(
                items: urls.map { TrashPlanItem(sourceURL: $0, bytes: 0, category: .largeFile, reason: "") },
                approvedRoots: Self.uniqueRoots(approvedRoots)
            )
            return CleanupPlanValidation(
                state: .ready,
                title: "Plan ready",
                detail: "\(counted(plan.items.count, "file or folder", plural: "files & folders")) ready to remove.",
                warnings: warnings
            )
        } catch {
            return CleanupPlanValidation(state: .blocked, title: "Plan blocked", detail: Self.describe(error), warnings: warnings)
        }
    }

    static func uniqueRoots(_ roots: [URL]) -> [URL] {
        Array(Dictionary(grouping: roots, by: { $0.standardizedFileURL.path }).compactMap { $0.value.first })
    }

    static func describe(_ error: Error) -> String {
        guard let error = error as? TrashPlanError else {
            return error.localizedDescription
        }

        switch error {
        case .emptyPlan:
            return "Select at least one item before cleaning."
        case .outsideApprovedRoots(let url):
            return "Blocked: \(url.lastPathComponent) is outside approved scan roots."
        case .duplicateGroupWouldRemoveAllCopies:
            return "Blocked: duplicate cleanup cannot remove every copy."
        case .systemAppBlocked(let url):
            return "Blocked: \(url.lastPathComponent) is a system app."
        case .symbolicLinkBlocked(let url):
            return "Blocked: \(url.lastPathComponent) is a symbolic link."
        }
    }
}
