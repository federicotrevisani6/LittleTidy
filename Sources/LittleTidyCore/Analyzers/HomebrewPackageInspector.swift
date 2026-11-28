import Foundation

public struct HomebrewFormulaInfo: Identifiable, Sendable, Equatable {
    public let rowID: UUID
    public var id: String { name }
    public let name: String
    public let baseFamily: String
    public let installedVersions: [String]
    public let isPinned: Bool
    public let installedOnRequest: Bool
    public let requiredBy: [String]
    public let bytes: Int64

    public var hasMultipleVersionsInCellar: Bool {
        installedVersions.count > 1
    }

    public var isStandalone: Bool {
        requiredBy.isEmpty
    }

    public var canSafelyUninstall: Bool {
        !isPinned && requiredBy.isEmpty
    }

    public init(
        name: String,
        installedVersions: [String],
        isPinned: Bool,
        installedOnRequest: Bool,
        requiredBy: [String],
        bytes: Int64
    ) {
        self.rowID = StableRowID.uuid(for: name)
        self.name = name
        self.baseFamily = Self.familyName(for: name)
        self.installedVersions = installedVersions
        self.isPinned = isPinned
        self.installedOnRequest = installedOnRequest
        self.requiredBy = requiredBy
        self.bytes = bytes
    }

    /// Extracts the shared family name for side-by-side versioned formulae
    /// (e.g. `python@3.12` -> `python`, `node@20` -> `node`, `openssl@3` -> `openssl`).
    public static func familyName(for formulaName: String) -> String {
        if let atIndex = formulaName.firstIndex(of: "@") {
            return String(formulaName[..<atIndex])
        }
        return formulaName
    }
}

public struct HomebrewVersionedFamily: Identifiable, Sendable, Equatable {
    public let rowID: UUID
    public var id: String { family }
    public let family: String
    public let formulae: [HomebrewFormulaInfo]

    public var totalBytes: Int64 {
        formulae.reduce(0) { $0 + $1.bytes }
    }

    public init(family: String, formulae: [HomebrewFormulaInfo]) {
        self.rowID = StableRowID.uuid(for: family)
        self.family = family
        self.formulae = formulae
    }
}

public struct HomebrewPackageInventory: Sendable, Equatable {
    public let brewExecutable: URL?
    public let formulae: [HomebrewFormulaInfo]
    public let versionedFamilies: [HomebrewVersionedFamily]
    public let pinnedFormulae: [HomebrewFormulaInfo]
    public let standaloneFormulae: [HomebrewFormulaInfo]
    public let totalCellarBytes: Int64

    public init(brewExecutable: URL?, formulae: [HomebrewFormulaInfo]) {
        self.brewExecutable = brewExecutable
        let sorted = formulae.sorted {
            if $0.bytes == $1.bytes {
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return $0.bytes > $1.bytes
        }
        self.formulae = sorted
        self.totalCellarBytes = sorted.reduce(0) { $0 + $1.bytes }
        self.pinnedFormulae = sorted.filter(\.isPinned)
        self.standaloneFormulae = sorted.filter(\.isStandalone)

        let grouped = Dictionary(grouping: sorted, by: \.baseFamily)
        self.versionedFamilies = grouped.compactMap { family, members in
            guard members.count >= 2 else { return nil }
            let orderedMembers = members.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            return HomebrewVersionedFamily(family: family, formulae: orderedMembers)
        }
        .sorted {
            if $0.totalBytes == $1.totalBytes {
                return $0.family.localizedStandardCompare($1.family) == .orderedAscending
            }
            return $0.totalBytes > $1.totalBytes
        }
    }

    public static let empty = HomebrewPackageInventory(brewExecutable: nil, formulae: [])
}

public struct HomebrewUninstallResult: Sendable, Equatable {
    public let formulaName: String
    public let succeeded: Bool
    public let reclaimedBytes: Int64
    public let message: String

    public init(formulaName: String, succeeded: Bool, reclaimedBytes: Int64, message: String) {
        self.formulaName = formulaName
        self.succeeded = succeeded
        self.reclaimedBytes = reclaimedBytes
        self.message = message
    }
}

/// Inspects installed Homebrew formulae (including side-by-side versioned formulae and pinned packages)
/// and uninstalls individual formulae strictly through `brew uninstall` without `--force` or `--ignore-dependencies`.
public actor HomebrewPackageInspector {
    private let knownExecutables: [URL]
    private let runner: any DeveloperToolCommandRunning
    private let validateExecutable: @Sendable (String) -> Bool
    private let fileManager = FileManager.default

    public init(
        knownExecutables: [URL] = HomebrewCleanup.knownExecutables,
        runner: any DeveloperToolCommandRunning = BoundedCommandRunner(timeout: 120, environment: HomebrewCleanup.environment),
        validateExecutable: @escaping @Sendable (String) -> Bool = HomebrewCleanup.isKnownExecutable
    ) {
        self.knownExecutables = knownExecutables
        self.runner = runner
        self.validateExecutable = validateExecutable
    }

    /// Strict allowlist for Homebrew formula names so flags or path characters can never be passed to `brew`.
    public static func isValidFormulaName(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("-") else { return false }
        return name.range(of: #"^[A-Za-z0-9][A-Za-z0-9@._+-]*$"#, options: .regularExpression) != nil
    }

    public func inspect() async throws -> HomebrewPackageInventory {
        guard let brew = knownExecutables.first(where: { fileManager.isExecutableFile(atPath: $0.path) }) else {
            return .empty
        }
        let output = try await runner.run(
            executable: brew,
            arguments: ["info", "--json=v2", "--installed"]
        )
        let cellar = HomebrewCleanup.cellarDirectory(forExecutable: brew)
        return try Self.parse(jsonData: output.standardOutput, brewExecutable: brew) { formulaName in
            let folder = cellar.appendingPathComponent(formulaName, isDirectory: true)
            return Self.directoryAllocatedSize(at: folder)
        }
    }

    public func uninstall(formula: HomebrewFormulaInfo, brewExecutable: URL) async -> HomebrewUninstallResult {
        guard validateExecutable(brewExecutable.path) else {
            return HomebrewUninstallResult(
                formulaName: formula.name,
                succeeded: false,
                reclaimedBytes: 0,
                message: "Refused: Homebrew binary is not in a standard installation location."
            )
        }
        guard Self.isValidFormulaName(formula.name) else {
            return HomebrewUninstallResult(
                formulaName: formula.name,
                succeeded: false,
                reclaimedBytes: 0,
                message: "Refused: invalid Homebrew formula name."
            )
        }
        if formula.isPinned {
            return HomebrewUninstallResult(
                formulaName: formula.name,
                succeeded: false,
                reclaimedBytes: 0,
                message: "\(formula.name) is pinned. Run `brew unpin \(formula.name)` first if you intend to remove it."
            )
        }
        if !formula.requiredBy.isEmpty {
            let deps = formula.requiredBy.prefix(4).joined(separator: ", ")
            return HomebrewUninstallResult(
                formulaName: formula.name,
                succeeded: false,
                reclaimedBytes: 0,
                message: "\(formula.name) is still required by \(deps)."
            )
        }

        let cellarFolder = HomebrewCleanup.cellarDirectory(forExecutable: brewExecutable)
            .appendingPathComponent(formula.name, isDirectory: true)
        let bytesBefore = Self.directoryAllocatedSize(at: cellarFolder)

        do {
            // Never pass --force or --ignore-dependencies: Homebrew itself stays a fail-closed guardrail.
            _ = try await runner.run(
                executable: brewExecutable,
                arguments: ["uninstall", formula.name]
            )
            let bytesAfter = Self.directoryAllocatedSize(at: cellarFolder)
            let reclaimed = max(0, bytesBefore - bytesAfter)
            return HomebrewUninstallResult(
                formulaName: formula.name,
                succeeded: true,
                reclaimedBytes: reclaimed,
                message: "Uninstalled \(formula.name) via brew uninstall."
            )
        } catch {
            return HomebrewUninstallResult(
                formulaName: formula.name,
                succeeded: false,
                reclaimedBytes: 0,
                message: error.localizedDescription
            )
        }
    }

    public static func parse(
        jsonData: Data,
        brewExecutable: URL,
        sizeProvider: (String) -> Int64
    ) throws -> HomebrewPackageInventory {
        let payload = try JSONDecoder().decode(BrewInfoV2Payload.self, from: jsonData)
        let installedSet = Set(payload.formulae.map(\.name))

        var reverseDeps: [String: Set<String>] = [:]
        for formula in payload.formulae {
            for installRecord in formula.installed {
                for dep in installRecord.runtimeDependencies ?? [] {
                    let depName = dep.fullName.split(separator: "/").last.map(String.init) ?? dep.fullName
                    if installedSet.contains(depName), depName != formula.name {
                        reverseDeps[depName, default: []].insert(formula.name)
                    }
                }
            }
        }

        let formulae: [HomebrewFormulaInfo] = payload.formulae.map { raw in
            let versions = raw.installed.map(\.version)
            let onRequest = raw.installed.contains { $0.installedOnRequest == true }
            let dependents = (reverseDeps[raw.name] ?? []).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
            return HomebrewFormulaInfo(
                name: raw.name,
                installedVersions: versions,
                isPinned: raw.pinned ?? false,
                installedOnRequest: onRequest,
                requiredBy: dependents,
                bytes: max(0, sizeProvider(raw.name))
            )
        }

        return HomebrewPackageInventory(brewExecutable: brewExecutable, formulae: formulae)
    }

    private static func directoryAllocatedSize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }
}

private struct BrewInfoV2Payload: Decodable {
    let formulae: [RawFormula]

    struct RawFormula: Decodable {
        let name: String
        let pinned: Bool?
        let installed: [InstallRecord]
    }

    struct InstallRecord: Decodable {
        let version: String
        let installedOnRequest: Bool?
        let runtimeDependencies: [RuntimeDependency]?

        enum CodingKeys: String, CodingKey {
            case version
            case installedOnRequest = "installed_on_request"
            case runtimeDependencies = "runtime_dependencies"
        }
    }

    struct RuntimeDependency: Decodable {
        let fullName: String

        enum CodingKeys: String, CodingKey {
            case fullName = "full_name"
        }
    }
}
