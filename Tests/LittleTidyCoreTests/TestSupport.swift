import Foundation
@testable import LittleTidyCore

struct TemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LittleTidyCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}

extension FileRemover {
    /// Moves items to a temporary folder, so tests leave the user's Trash alone.
    static func fakeTrash() throws -> FileRemover {
        let folder = try TemporaryDirectory().url.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return FileRemover(trash: { url in
            let destination = folder.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        })
    }
}

/// Gives the next open-file list at each reading, then repeats the last one.
actor ScriptedOpenFiles: DeveloperToolActivityChecking {
    private var snapshots: [OpenFileSnapshot?]
    private(set) var readings = 0

    init(_ snapshots: [OpenFileSnapshot?]) { self.snapshots = snapshots }

    func isXcodeRunning() async -> Bool { false }
    func openFileSnapshot() async -> OpenFileSnapshot? {
        readings += 1
        return snapshots.count > 1 ? snapshots.removeFirst() : snapshots[0]
    }
}

func record(for url: URL) throws -> FileRecord {
    let values = try url.resourceValues(forKeys: [
        .fileSizeKey,
        .totalFileAllocatedSizeKey,
        .creationDateKey,
        .contentModificationDateKey,
        .contentAccessDateKey,
        .typeIdentifierKey,
        .isHiddenKey,
        .volumeIdentifierKey,
        .fileResourceIdentifierKey
    ])

    return FileRecord(
        url: url,
        fileSize: Int64(values.fileSize ?? 0),
        allocatedSize: values.totalFileAllocatedSize.map(Int64.init),
        creationDate: values.creationDate,
        modificationDate: values.contentModificationDate,
        lastAccessDate: values.contentAccessDate,
        contentType: values.typeIdentifier,
        isHidden: values.isHidden ?? false,
        volumeIdentifier: values.volumeIdentifier?.description,
        fileResourceIdentifier: values.fileResourceIdentifier.map { String(describing: $0) }
    )
}
