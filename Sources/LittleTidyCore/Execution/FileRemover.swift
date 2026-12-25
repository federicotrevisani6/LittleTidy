import Foundation

/// The one place where reviewed files are moved to the Trash or deleted.
/// Executors decide whether an item may go; this step makes sure that it goes
/// whole or not at all. `TrashEmptier` keeps its own step, because it works
/// inside the Trash and removes links on purpose.
public struct FileRemover: Sendable {
    public typealias Trasher = @Sendable (URL) throws -> URL?

    public struct Removal: Equatable, Sendable {
        /// Where the item is in the Trash. Nil after a permanent delete, or
        /// when macOS did not say.
        public let trashURL: URL?
        public let isPermanent: Bool
        /// Something is at the original path again, for example a cache that
        /// its app wrote anew.
        public let reappeared: Bool

        /// Set when the space was not freed for good.
        var comeback: Comeback? {
            reappeared ? Comeback(trashURL: trashURL, isPermanent: isPermanent) : nil
        }
    }

    /// The item was removed, but an app created it again right away. Trying
    /// again would only add another copy to the Trash.
    public struct Comeback: LocalizedError, Equatable {
        /// Where the removed copy is. Nil after a permanent delete, or when
        /// macOS did not say.
        public let trashURL: URL?
        public let isPermanent: Bool

        var message: String {
            isPermanent
                ? "Deleted, but an app created it again right away."
                : "Moved to Trash, but an app created it again right away."
        }

        public var errorDescription: String? { message }
    }

    public enum Refusal: LocalizedError, Equatable {
        case missing
        case symbolicLink
        /// A permanent delete would stop halfway on these files.
        case obstacles(DeletionObstacles)

        public var errorDescription: String? {
            switch self {
            case .missing:
                "The item no longer exists."
            case .symbolicLink:
                "The item is a symbolic link. LittleTidy never removes links."
            case .obstacles(let obstacles) where obstacles.isItemLocked:
                // macOS cannot move a locked item to the Trash either.
                "Not deleted: the item is locked. Unlock it with Get Info in Finder, then try again."
            case .obstacles(let obstacles):
                "Not deleted: \(obstacles.explanation). You can try Move to Trash instead."
            }
        }
    }

    public static let systemTrash: Trasher = { url in
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    private let trash: Trasher
    private let obstacles: @Sendable (URL) -> DeletionObstacles

    public init(
        trash: @escaping Trasher = FileRemover.systemTrash,
        obstacles: @escaping @Sendable (URL) -> DeletionObstacles = { DeletionPreflight.obstacles(at: $0) }
    ) {
        self.trash = trash
        self.obstacles = obstacles
    }

    /// Never swaps one kind of removal for the other: the user chose it.
    public func remove(_ url: URL, mode: DeletionMode) throws -> Removal {
        switch Self.fileType(at: url) {
        case nil: throw Refusal.missing
        case .typeSymbolicLink: throw Refusal.symbolicLink
        default: break
        }

        var trashURL: URL?
        switch mode {
        case .moveToTrash:
            trashURL = try trash(url)
        case .permanentDelete:
            let found = obstacles(url)
            guard found.isEmpty else { throw Refusal.obstacles(found) }
            try FileManager.default.removeItem(at: url)
        }
        return Removal(trashURL: trashURL, isPermanent: mode.isPermanent, reappeared: Self.fileType(at: url) != nil)
    }

    /// Does not follow links, unlike `fileExists`.
    private static func fileType(at url: URL) -> FileAttributeType? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
    }
}

/// The open files during one cleanup run. A long run reads them again, so a
/// file opened after it started is still noticed.
struct RecentOpenFiles {
    private let maxAge: Duration
    private let read: @Sendable () async -> OpenFileSnapshot?
    private var last: (snapshot: OpenFileSnapshot?, startedAt: ContinuousClock.Instant)?

    /// A quarter of a second by default. One reading takes over a tenth, so
    /// reading for every item would add minutes to a run of a thousand files.
    init(maxAge: Duration? = nil, read: @escaping @Sendable () async -> OpenFileSnapshot?) {
        self.maxAge = maxAge ?? .milliseconds(250)
        self.read = read
    }

    /// Fails closed: after one failed reading, the rest of the run gets nil.
    mutating func snapshot(readAgain: Bool = false) async -> OpenFileSnapshot? {
        if let last {
            guard last.snapshot != nil else { return nil }
            if !readAgain, last.startedAt.duration(to: .now) < maxAge { return last.snapshot }
        }
        let startedAt = ContinuousClock.now
        let snapshot = await read()
        last = (snapshot, startedAt)
        return snapshot
    }
}

/// Why an item must stay: something uses it, or nobody could check.
enum OpenFileBlock: Equatable {
    case unverified
    case inUse([OpenFileProcess])

    /// Fails closed: a nil snapshot is a block.
    init?(for url: URL, in snapshot: OpenFileSnapshot?) {
        guard let snapshot else { self = .unverified; return }
        guard snapshot.containsPath(within: url) else { return nil }
        self = .inUse(snapshot.processes(within: url))
    }

    func message(_ noun: String) -> String {
        switch self {
        case .unverified:
            "LittleTidy could not check for open files, so it cannot confirm nothing is using this \(noun). It was not removed."
        case .inUse(let processes) where processes.isEmpty:
            "An app has this \(noun), or a file inside it, open. Quit it and try again."
        case .inUse(let processes):
            "In use by \(Self.names(of: processes)). Quit it and try again."
        }
    }

    static func names(of processes: [OpenFileProcess]) -> String {
        let shown = processes.prefix(3).map(\.displayLabel).joined(separator: ", ")
        return processes.count > 3 ? "\(shown) (+\(processes.count - 3) more)" : shown
    }
}
