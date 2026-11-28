import Foundation
import Testing
@testable import LittleTidyCore

private actor MockCommandRunner: DeveloperToolCommandRunning {
    var recordedCommands: [(executable: String, arguments: [String])] = []
    let handler: @Sendable (URL, [String]) throws -> DeveloperToolCommandResult

    init(handler: @escaping @Sendable (URL, [String]) throws -> DeveloperToolCommandResult) {
        self.handler = handler
    }

    func run(executable: URL, arguments: [String]) async throws -> DeveloperToolCommandResult {
        recordedCommands.append((executable.path, arguments))
        return try handler(executable, arguments)
    }
}

@Suite("Homebrew Package Inspector and Claude Orphans")
struct HomebrewAndClaudeOrphanTests {
    @Test("Parses side-by-side versioned formulae, pinned status, and reverse dependencies")
    func parsesBrewInfoV2() throws {
        let json = """
        {
          "formulae": [
            {
              "name": "python@3.11",
              "pinned": false,
              "installed": [{ "version": "3.11.10", "installed_on_request": true, "runtime_dependencies": [{ "full_name": "openssl@3" }] }]
            },
            {
              "name": "python@3.12",
              "pinned": false,
              "installed": [{ "version": "3.12.7", "installed_on_request": true, "runtime_dependencies": [{ "full_name": "openssl@3" }] }]
            },
            {
              "name": "node@20",
              "pinned": true,
              "installed": [{ "version": "20.18.0", "installed_on_request": true, "runtime_dependencies": [] }]
            },
            {
              "name": "openssl@3",
              "pinned": false,
              "installed": [{ "version": "3.4.0", "installed_on_request": false, "runtime_dependencies": [] }]
            }
          ]
        }
        """
        let sizes: [String: Int64] = [
            "python@3.11": 180_000_000,
            "python@3.12": 210_000_000,
            "node@20": 95_000_000,
            "openssl@3": 40_000_000
        ]
        let brew = URL(fileURLWithPath: "/opt/homebrew/bin/brew")
        let inventory = try HomebrewPackageInspector.parse(
            jsonData: Data(json.utf8),
            brewExecutable: brew,
            sizeProvider: { sizes[$0] ?? 0 }
        )

        #expect(inventory.formulae.count == 4)
        #expect(inventory.versionedFamilies.count == 1)
        #expect(inventory.versionedFamilies.first?.family == "python")
        #expect(inventory.versionedFamilies.first?.formulae.map(\.name) == ["python@3.11", "python@3.12"])
        #expect(inventory.versionedFamilies.first?.totalBytes == 390_000_000)

        let openssl = try #require(inventory.formulae.first { $0.name == "openssl@3" })
        #expect(openssl.requiredBy == ["python@3.11", "python@3.12"])
        #expect(openssl.canSafelyUninstall == false)

        let node = try #require(inventory.formulae.first { $0.name == "node@20" })
        #expect(node.isPinned == true)
        #expect(node.canSafelyUninstall == false)
        #expect(inventory.pinnedFormulae.map(\.name) == ["node@20"])

        let py311 = try #require(inventory.formulae.first { $0.name == "python@3.11" })
        #expect(py311.canSafelyUninstall == true)
    }

    @Test("Formula name validator blocks flags and unsafe characters")
    func validatesFormulaNamesStrictly() {
        #expect(HomebrewPackageInspector.isValidFormulaName("python@3.12"))
        #expect(HomebrewPackageInspector.isValidFormulaName("c++"))
        #expect(!HomebrewPackageInspector.isValidFormulaName("--force"))
        #expect(!HomebrewPackageInspector.isValidFormulaName("-v"))
        #expect(!HomebrewPackageInspector.isValidFormulaName("foo/bar"))
        #expect(!HomebrewPackageInspector.isValidFormulaName("foo; rm -rf /"))
        #expect(!HomebrewPackageInspector.isValidFormulaName(""))
    }

    @Test("Uninstaller enforces known brew path, pinned/dependent guards, and runs brew uninstall without --force")
    func uninstallerSafetyGuardsAndExecution() async {
        let runner = MockCommandRunner { _, _ in
            DeveloperToolCommandResult(standardOutput: Data(), standardError: Data())
        }
        let inspector = HomebrewPackageInspector(
            knownExecutables: [URL(fileURLWithPath: "/opt/homebrew/bin/brew")],
            runner: runner,
            validateExecutable: HomebrewCleanup.isKnownExecutable
        )

        let untrustedBrew = URL(fileURLWithPath: "/tmp/fake-brew")
        let safeFormula = HomebrewFormulaInfo(
            name: "python@3.11",
            installedVersions: ["3.11.10"],
            isPinned: false,
            installedOnRequest: true,
            requiredBy: [],
            bytes: 100
        )
        let badBrewResult = await inspector.uninstall(formula: safeFormula, brewExecutable: untrustedBrew)
        #expect(!badBrewResult.succeeded)

        let pinnedFormula = HomebrewFormulaInfo(
            name: "node@20",
            installedVersions: ["20.0.0"],
            isPinned: true,
            installedOnRequest: true,
            requiredBy: [],
            bytes: 100
        )
        let brew = URL(fileURLWithPath: "/opt/homebrew/bin/brew")
        let pinnedResult = await inspector.uninstall(formula: pinnedFormula, brewExecutable: brew)
        #expect(!pinnedResult.succeeded)
        #expect(pinnedResult.message.contains("pinned"))

        let requiredFormula = HomebrewFormulaInfo(
            name: "openssl@3",
            installedVersions: ["3.4.0"],
            isPinned: false,
            installedOnRequest: false,
            requiredBy: ["python@3.12"],
            bytes: 100
        )
        let requiredResult = await inspector.uninstall(formula: requiredFormula, brewExecutable: brew)
        #expect(!requiredResult.succeeded)
        #expect(requiredResult.message.contains("python@3.12"))

        // Valid standalone formula calls `brew uninstall python@3.11` with no --force.
        let ok = await inspector.uninstall(formula: safeFormula, brewExecutable: brew)
        #expect(ok.succeeded)
        let recorded = await runner.recordedCommands
        #expect(recorded.count == 1)
        #expect(recorded.first?.executable == "/opt/homebrew/bin/brew")
        #expect(recorded.first?.arguments == ["uninstall", "python@3.11"])
    }

    @Test("Claude project analyzer flags orphaned projects whose original folder no longer exists")
    func detectsOrphanedClaudeProjects() async throws {
        let temp = try TemporaryDirectory()
        let home = temp.url
        let existingWorkspace = home.appendingPathComponent("Projects/ActiveApp", isDirectory: true)
        try FileManager.default.createDirectory(at: existingWorkspace, withIntermediateDirectories: true)

        let projectsDir = home.appendingPathComponent(".claude/projects", isDirectory: true)
        let activeProject = projectsDir.appendingPathComponent("-Users-test-ActiveApp", isDirectory: true)
        let orphanProject = projectsDir.appendingPathComponent("-Users-test-DeletedApp", isDirectory: true)
        try FileManager.default.createDirectory(at: activeProject, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: orphanProject, withIntermediateDirectories: true)

        // Active project identified via sessions-index.json
        let activeIndex = #"{"originalPath":"\#(existingWorkspace.path)"}"#
        try Data(activeIndex.utf8).write(to: activeProject.appendingPathComponent("sessions-index.json"))
        try Data(repeating: 1, count: 4096).write(to: activeProject.appendingPathComponent("transcript.jsonl"))

        // Orphaned project identified via jsonl `cwd` pointing to a deleted folder
        let deletedPath = home.appendingPathComponent("Projects/DeletedApp").path
        let orphanLine = #"{"type":"user","cwd":"\#(deletedPath)"}"# + "\n"
        try Data(orphanLine.utf8).write(to: orphanProject.appendingPathComponent("session.jsonl"))

        let analyzer = DeveloperStorageAnalyzer(
            homeDirectory: home,
            homebrewExecutables: []
        )
        let inventory = try await analyzer.analyze()

        let activeItem = try #require(inventory.items.first { $0.url?.lastPathComponent == "-Users-test-ActiveApp" })
        let orphanItem = try #require(inventory.items.first { $0.url?.lastPathComponent == "-Users-test-DeletedApp" })

        #expect(activeItem.name == "Claude Project · ActiveApp")
        #expect(!activeItem.detail.contains("Orphaned"))
        #expect(activeItem.recommendation == .review)

        #expect(orphanItem.name == "Claude Orphaned Project · DeletedApp")
        #expect(orphanItem.detail.contains("Orphaned project"))
        #expect(orphanItem.recommendation == .review)
    }
}
