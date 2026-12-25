import Foundation

public struct StorageLocation: Identifiable, Codable, Equatable, Sendable {
    public let rowID: UUID
    public var id: String { path }
    public let name: String
    public let path: String
    public let explanation: String

    private enum CodingKeys: String, CodingKey {
        case name, path, explanation
    }

    public init(name: String, path: String, explanation: String) {
        self.rowID = StableRowID.uuid(for: path)
        self.name = name; self.path = path; self.explanation = explanation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let path = try container.decode(String.self, forKey: .path)
        self.rowID = StableRowID.uuid(for: path)
        self.name = try container.decode(String.self, forKey: .name)
        self.path = path
        self.explanation = try container.decode(String.self, forKey: .explanation)
    }
}

public struct StorageMeasurement: Identifiable, Codable, Equatable, Sendable {
    public var rowID: UUID { location.rowID }
    public var id: String { location.id }
    public let location: StorageLocation
    /// Nil means unknown, never an empty directory.
    public let bytes: Int64?
    public let issue: String?
    public init(location: StorageLocation, bytes: Int64?, issue: String? = nil) {
        self.location = location; self.bytes = bytes; self.issue = issue
    }
}

public struct StartupEntry: Identifiable, Codable, Equatable, Sendable {
    public let rowID: UUID
    public var id: String { path }
    public let name: String
    public let path: String
    public let executable: String?
    public let isSystemWide: Bool
    public let issue: String?

    private enum CodingKeys: String, CodingKey {
        case name, path, executable, isSystemWide, issue
    }

    public init(
        name: String,
        path: String,
        executable: String?,
        isSystemWide: Bool,
        issue: String?
    ) {
        self.rowID = StableRowID.uuid(for: path)
        self.name = name
        self.path = path
        self.executable = executable
        self.isSystemWide = isSystemWide
        self.issue = issue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let path = try container.decode(String.self, forKey: .path)
        self.rowID = StableRowID.uuid(for: path)
        self.name = try container.decode(String.self, forKey: .name)
        self.path = path
        self.executable = try container.decodeIfPresent(String.self, forKey: .executable)
        self.isSystemWide = try container.decode(Bool.self, forKey: .isSystemWide)
        self.issue = try container.decodeIfPresent(String.self, forKey: .issue)
    }
}
