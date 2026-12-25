import Foundation
import Testing
@testable import LittleTidyCore

@Suite("Developer storage")
struct DeveloperStorageTests {
    @Test("simctl parser preserves devices, runtimes, availability, and paths")
    func parsesSimulatorInventory() throws {
        let data = Data(
            """
            {
              "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-4": [
                  {
                    "name": "iPhone 16 Pro",
                    "udid": "DEVICE-1",
                    "state": "Shutdown",
                    "isAvailable": true,
                    "dataPath": "/tmp/device-1"
                  },
                  {
                    "name": "Old iPhone",
                    "udid": "DEVICE-2",
                    "state": "Shutdown",
                    "availability": "(unavailable, runtime profile not found)"
                  }
                ]
              },
              "runtimes": [
                {
                  "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-18-4",
                  "name": "iOS 18.4",
                  "version": "18.4",
                  "isAvailable": true,
                  "bundlePath": "/tmp/iOS 18.4.simruntime"
                }
              ]
            }
            """.utf8
        )

        let inventory = try SimulatorInventoryParser().parse(data)

        #expect(inventory.devices.count == 2)
        #expect(inventory.devices.first { $0.udid == "DEVICE-1" }?.dataPath == "/tmp/device-1")
        #expect(inventory.devices.first { $0.udid == "DEVICE-2" }?.isAvailable == false)
        #expect(inventory.runtimes == [
            SimulatorRuntimeRecord(
                identifier: "com.apple.CoreSimulator.SimRuntime.iOS-18-4",
                name: "iOS 18.4",
                version: "18.4",
                isAvailable: true,
                bundlePath: "/tmp/iOS 18.4.simruntime"
            )
        ])
    }

    @Test("runtime disk image parser uses exact installed size and deletion identifier")
    func parsesRuntimeDiskImages() throws {
        let data = Data(
            """
            {
              "RUNTIME-IMAGE-1": {
                "identifier": "RUNTIME-IMAGE-1",
                "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-18-4",
                "version": "18.4",
                "build": "22E240",
                "sizeBytes": 8123456789,
                "lastUsedAt": "2026-07-10T13:26:36Z",
                "deletable": true,
                "state": "Ready",
                "runtimeBundlePath": "/tmp/iOS 18.4.simruntime"
              }
            }
            """.utf8
        )

        let images = try SimulatorInventoryParser().parseRuntimeDiskImages(data)

        #expect(images.count == 1)
        #expect(images[0].identifier == "RUNTIME-IMAGE-1")
        #expect(images[0].sizeBytes == 8_123_456_789)
        #expect(images[0].isDeletable)
        #expect(images[0].lastUsedAt != nil)
    }

    @Test("policy protects active devices and recommends unavailable devices")
    func protectsActiveDevices() {
        let policy = DeveloperStoragePolicy()
        let active = policy.decision(for: .simulatorDevices, isAvailable: true, isActive: true)
        let unavailable = policy.decision(for: .simulatorDevices, isAvailable: false, isActive: false)
        let archive = policy.decision(for: .archives)

        #expect(active.recommendation == .protected)
        #expect(active.activity == .active)
        #expect(unavailable.recommendation == .recommended)
        #expect(unavailable.mechanism == .simctl)
        #expect(archive.recommendation == .protected)
    }

    @Test("analyzer inventories developer categories without flattening them into caches")
    func inventoriesDeveloperStorage() async throws {
        let home = try TemporaryDirectory().url
        let derivedData = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/App-abc123", isDirectory: true)
        let deviceSupport = home.appendingPathComponent("Library/Developer/Xcode/iOS DeviceSupport/18.4", isDirectory: true)
        let archive = home.appendingPathComponent("Library/Developer/Xcode/Archives/2026-07-01/App 01-07-26.xcarchive", isDirectory: true)
        let xctestDevices = home.appendingPathComponent("Library/Developer/XCTestDevices", isDirectory: true)
        let simulatorDevice = home.appendingPathComponent("Library/Developer/CoreSimulator/Devices/DEVICE-1/data", isDirectory: true)
        let runtime = home.appendingPathComponent("Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 18.4.simruntime", isDirectory: true)
        for directory in [derivedData, deviceSupport, archive, xctestDevices, simulatorDevice, runtime] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 4_096).write(to: directory.appendingPathComponent("payload.bin"))
        }

        let simctlJSON = Data(
            """
            {
              "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-4": [
                  {
                    "name": "iPhone 16 Pro",
                    "udid": "DEVICE-1",
                    "state": "Booted",
                    "isAvailable": true,
                    "dataPath": "\(simulatorDevice.path)"
                  }
                ]
              },
              "runtimes": [
                {
                  "identifier": "com.apple.CoreSimulator.SimRuntime.iOS-18-4",
                  "name": "iOS 18.4",
                  "version": "18.4",
                  "isAvailable": true,
                  "bundlePath": "\(runtime.path)"
                }
              ]
            }
            """.utf8
        )
        let spmCache = home.appendingPathComponent(".swiftpm/cache", isDirectory: true)
        let androidAVD = home.appendingPathComponent(".android/avd/Pixel_8.avd", isDirectory: true)
        let ollama = home.appendingPathComponent(".ollama/models", isDirectory: true)
        let huggingface = home.appendingPathComponent(".cache/huggingface/hub", isDirectory: true)
        let claudeCache = home.appendingPathComponent(".claude/cache", isDirectory: true)
        let claudeProjects = home.appendingPathComponent(".claude/projects", isDirectory: true)

        for directory in [spmCache, androidAVD, ollama, huggingface, claudeCache, claudeProjects] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 4_096).write(to: directory.appendingPathComponent("data.bin"))
        }

        let workspace = home.appendingPathComponent("Projects/App.xcodeproj")
        let infoPlist = try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": workspace.path], format: .xml, options: 0)
        try infoPlist.write(to: derivedData.appendingPathComponent("info.plist"))

        let analyzer = DeveloperStorageAnalyzer(
            homeDirectory: home,
            commandRunner: FixtureCommandRunner(output: simctlJSON),
            agentTemporaryRoot: home.appendingPathComponent("agent-tmp"), homebrewExecutables: []
        )

        let inventory = try await analyzer.analyze()

        #expect(inventory.items.contains {
            $0.category == .derivedData && $0.recommendation == .recommended
                && $0.name == "App" && $0.detail.hasPrefix("Project no longer exists")
        })
        #expect(inventory.items.contains { $0.category == .packageCaches && $0.recommendation == .recommended })
        #expect(inventory.items.contains { $0.category == .androidEmulators && $0.recommendation == .review })
        #expect(inventory.items.contains { $0.category == .aiModelsAndAgents && $0.name == "Ollama Models & Blobs" })
        #expect(inventory.items.contains { $0.category == .aiModelsAndAgents && $0.name == "Hugging Face Hub Models" })
        #expect(inventory.items.contains { $0.category == .aiCaches && $0.name == "Claude Code Cache" && $0.recommendation == .recommended })
        #expect(inventory.items.contains { $0.category == .aiGeneratedArtifacts && $0.name == "Claude Code Project Sessions" && $0.recommendation == .review })
        #expect(inventory.items.contains { $0.category == .deviceSupport })
        #expect(inventory.items.contains { $0.category == .archives && $0.recommendation == .protected })
        // The fixture's testing set lists only a device outside XCTestDevices,
        // and loose files below 1 MB are not reported.
        #expect(inventory.items.contains { $0.id == "xctest-device:DEVICE-1" && $0.recommendation == .protected })
        #expect(inventory.items.contains { $0.category == .simulatorDevices && $0.recommendation == .protected })
        #expect(inventory.items.contains { $0.category == .simulatorRuntimes && $0.recommendation == .review })
        #expect(inventory.bytes(for: .recommended) > 0)
        #expect(inventory.simulatorToolAvailable)
    }

    @Test("cleanup moves recommended rebuildable data to Trash")
    func trashesRecommendedData() async throws {
        let root = try TemporaryDirectory().url
        let derivedData = root.appendingPathComponent("DerivedData", isDirectory: true)
        try FileManager.default.createDirectory(at: derivedData, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1_024).write(to: derivedData.appendingPathComponent("build.o"))
        let decision = DeveloperStoragePolicy().decision(for: .derivedData)
        let item = makeItem(
            id: "derived",
            category: .derivedData,
            url: derivedData,
            decision: decision
        )

        let result = try await DeveloperStorageCleanupExecutor(activityChecker: FixedToolActivityChecker(isRunning: false), remover: .fakeTrash()).execute(items: [item])

        #expect(result.items.first?.status == .removed)
        #expect(!FileManager.default.fileExists(atPath: derivedData.path))
    }

    @Test("cleanup moves a manually selected protected archive to Trash")
    func trashesExplicitlySelectedArchive() async throws {
        let root = try TemporaryDirectory().url
        let archive = root.appendingPathComponent("App.xcarchive", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1_024).write(to: archive.appendingPathComponent("Info.plist"))
        let decision = DeveloperStoragePolicy().decision(for: .archives)
        let item = makeItem(id: "archive", category: .archives, url: archive, decision: decision)

        let result = try await DeveloperStorageCleanupExecutor(activityChecker: FixedToolActivityChecker(isRunning: false), remover: .fakeTrash()).execute(items: [item])

        #expect(result.items.first?.status == .removed)
        #expect(!FileManager.default.fileExists(atPath: archive.path))
    }

    @Test("cleanup revalidates unavailable simulator before deleting with simctl")
    func revalidatesSimulatorState() async throws {
        let deviceJSON = Data(
            """
            {
              "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-4": [
                  {
                    "name": "Old iPhone",
                    "udid": "DEVICE-OLD",
                    "state": "Shutdown",
                    "isAvailable": false
                  }
                ]
              }
            }
            """.utf8
        )
        let runner = ScriptedCommandRunner(results: [
            DeveloperToolCommandResult(standardOutput: deviceJSON),
            DeveloperToolCommandResult(standardOutput: Data())
        ])
        let decision = DeveloperStoragePolicy().decision(for: .simulatorDevices, isAvailable: false)
        let item = DeveloperStorageItem(
            id: "simulator-device:DEVICE-OLD",
            category: .simulatorDevices,
            name: "Old iPhone",
            detail: "Unavailable",
            url: nil,
            bytes: 2_000,
            activity: decision.activity,
            recoverability: decision.recoverability,
            cleanupMechanism: decision.mechanism,
            consequence: decision.consequence,
            recommendation: decision.recommendation,
            recommendationReason: decision.reason,
            externalIdentifier: "DEVICE-OLD",
            isAvailable: false
        )

        let result = await DeveloperStorageCleanupExecutor(
            commandRunner: runner,
            activityChecker: FixedToolActivityChecker(isRunning: false)
        ).execute(items: [item])
        let calls = await runner.calls

        #expect(result.items.first?.status == .removed)
        #expect(calls.count == 2)
        #expect(calls.last?.arguments == ["simctl", "delete", "DEVICE-OLD"])
    }

    @Test("cleanup allows an explicitly reviewed shutdown simulator")
    func deletesReviewedShutdownSimulator() async throws {
        let deviceJSON = Data(
            """
            {
              "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-4": [
                  {
                    "name": "Reviewed iPhone",
                    "udid": "DEVICE-REVIEW",
                    "state": "Shutdown",
                    "isAvailable": true
                  }
                ]
              }
            }
            """.utf8
        )
        let runner = ScriptedCommandRunner(results: [
            DeveloperToolCommandResult(standardOutput: deviceJSON),
            DeveloperToolCommandResult(standardOutput: Data())
        ])
        let decision = DeveloperStoragePolicy().decision(for: .simulatorDevices)
        let item = simulatorItem(id: "DEVICE-REVIEW", decision: decision)

        let result = await DeveloperStorageCleanupExecutor(
            commandRunner: runner,
            activityChecker: FixedToolActivityChecker(isRunning: false)
        ).execute(items: [item])
        let calls = await runner.calls

        #expect(result.items.first?.status == .removed)
        #expect(calls.last?.arguments == ["simctl", "delete", "DEVICE-REVIEW"])
    }

    @Test("cleanup blocks a reviewed simulator that is no longer shut down", arguments: ["Booted", "Booting", "Shutting Down", "Creating"])
    func blocksReviewedSimulatorAfterBoot(state: String) async throws {
        let deviceJSON = Data(
            """
            {
              "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-4": [
                  {
                    "name": "Reviewed iPhone",
                    "udid": "DEVICE-REVIEW",
                    "state": "\(state)",
                    "isAvailable": true
                  }
                ]
              }
            }
            """.utf8
        )
        let runner = ScriptedCommandRunner(results: [
            DeveloperToolCommandResult(standardOutput: deviceJSON)
        ])
        let decision = DeveloperStoragePolicy().decision(for: .simulatorDevices)
        let item = simulatorItem(id: "DEVICE-REVIEW", decision: decision)

        let result = await DeveloperStorageCleanupExecutor(
            commandRunner: runner,
            activityChecker: FixedToolActivityChecker(isRunning: false)
        ).execute(items: [item])
        let calls = await runner.calls

        #expect(result.items.first?.status == .skipped)
        #expect(calls.count == 1)
    }

    @Test("runtime cleanup revalidates runtime and dependencies before supported deletion")
    func revalidatesRuntime() async throws {
        let runtimeJSON = Data(
            """
            {
              "RUNTIME-IMAGE-1": {
                "identifier": "RUNTIME-IMAGE-1",
                "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-18-4",
                "version": "18.4",
                "build": "22E240",
                "sizeBytes": 8123456789,
                "deletable": true,
                "state": "Ready"
              }
            }
            """.utf8
        )
        let devicesJSON = Data("{\"devices\":{}}".utf8)
        let runner = ScriptedCommandRunner(results: [
            DeveloperToolCommandResult(standardOutput: runtimeJSON),
            DeveloperToolCommandResult(standardOutput: devicesJSON),
            DeveloperToolCommandResult(standardOutput: Data())
        ])
        let decision = DeveloperStoragePolicy().decision(for: .simulatorRuntimes)
        let item = DeveloperStorageItem(
            id: "simulator-runtime:RUNTIME-IMAGE-1",
            category: .simulatorRuntimes,
            name: "iOS 18.4",
            detail: "Version 18.4",
            url: nil,
            bytes: 8_123_456_789,
            activity: decision.activity,
            recoverability: decision.recoverability,
            cleanupMechanism: decision.mechanism,
            consequence: decision.consequence,
            recommendation: decision.recommendation,
            recommendationReason: decision.reason,
            externalIdentifier: "RUNTIME-IMAGE-1",
            isAvailable: true
        )

        let result = await DeveloperStorageCleanupExecutor(
            commandRunner: runner,
            activityChecker: FixedToolActivityChecker(isRunning: false)
        ).execute(items: [item])
        let calls = await runner.calls

        #expect(result.items.first?.status == .removed)
        #expect(calls.last?.arguments == ["simctl", "runtime", "delete", "RUNTIME-IMAGE-1"])
    }

    private func makeItem(
        id: String,
        category: DeveloperStorageCategory,
        url: URL,
        decision: DeveloperStorageDecision
    ) -> DeveloperStorageItem {
        DeveloperStorageItem(
            id: id,
            category: category,
            name: url.lastPathComponent,
            detail: category.displayName,
            url: url,
            bytes: 1_024,
            activity: decision.activity,
            recoverability: decision.recoverability,
            cleanupMechanism: decision.mechanism,
            consequence: decision.consequence,
            recommendation: decision.recommendation,
            recommendationReason: decision.reason,
            isAvailable: true
        )
    }

    private func simulatorItem(id: String, decision: DeveloperStorageDecision) -> DeveloperStorageItem {
        DeveloperStorageItem(
            id: "simulator-device:\(id)",
            category: .simulatorDevices,
            name: "Reviewed iPhone",
            detail: "Shutdown",
            url: nil,
            bytes: 2_000,
            activity: decision.activity,
            recoverability: decision.recoverability,
            cleanupMechanism: decision.mechanism,
            consequence: decision.consequence,
            recommendation: decision.recommendation,
            recommendationReason: decision.reason,
            externalIdentifier: id,
            isAvailable: true
        )
    }

    @Test("cleanup blocks data that needs Xcode closed while Xcode is running")
    func blocksCleanupWhileXcodeRuns() async throws {
        let root = try TemporaryDirectory().url
        let support = root.appendingPathComponent("18.4", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let decision = DeveloperStoragePolicy().decision(for: .deviceSupport)
        let item = makeItem(id: "support", category: .deviceSupport, url: support, decision: decision)

        let result = await DeveloperStorageCleanupExecutor(
            activityChecker: FixedToolActivityChecker(isRunning: true)
        ).execute(items: [item])

        #expect(result.items.first?.status == .skipped)
        #expect(result.items.first?.message.contains("Quit Xcode") == true)
        #expect(FileManager.default.fileExists(atPath: support.path))
    }

    @Test("cleanup stops remaining operations when Xcode opens during a batch")
    func stopsBatchWhenXcodeOpens() async throws {
        let root = try TemporaryDirectory().url
        let first = root.appendingPathComponent("First", isDirectory: true)
        let second = root.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        let decision = DeveloperStoragePolicy().decision(for: .deviceSupport)
        let items = [
            makeItem(id: "first", category: .deviceSupport, url: first, decision: decision),
            makeItem(id: "second", category: .deviceSupport, url: second, decision: decision)
        ]

        let result = try await DeveloperStorageCleanupExecutor(
            activityChecker: SequencedToolActivityChecker(states: [false, true]),
            remover: .fakeTrash()
        ).execute(items: items)

        #expect(result.items.map(\.status) == [.removed, .skipped])
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
    }

    @Test("inventories multi-platform DeviceSupport, review-tier Maven repo, and per-project build folders")
    func inventoriesExpandedDeveloperLocationsAndProjectBuildFolders() async throws {
        let home = try TemporaryDirectory().url.resolvingSymlinksInPath()
        let watchSupport = home.appendingPathComponent("Library/Developer/Xcode/watchOS DeviceSupport/11.0 (22R349)", isDirectory: true)
        let visionSupport = home.appendingPathComponent("Library/Developer/Xcode/visionOS DeviceSupport/2.0 (22N320)", isDirectory: true)
        let mavenRepo = home.appendingPathComponent(".m2/repository", isDirectory: true)
        let swiftProject = home.appendingPathComponent("Developer/SamplePkg", isDirectory: true)
        let swiftBuild = swiftProject.appendingPathComponent(".build", isDirectory: true)
        let nodeProject = home.appendingPathComponent("Developer/WebApp", isDirectory: true)
        let nodeModules = nodeProject.appendingPathComponent("node_modules", isDirectory: true)

        for dir in [watchSupport, visionSupport, mavenRepo, swiftBuild, nodeModules] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 4, count: 1_500_000).write(to: dir.appendingPathComponent("payload.bin"))
        }
        try Data("// swift-tools-version: 6.0\n".utf8).write(to: swiftProject.appendingPathComponent("Package.swift"))
        try Data("{\"name\":\"webapp\"}\n".utf8).write(to: nodeProject.appendingPathComponent("package.json"))

        let analyzer = DeveloperStorageAnalyzer(
            homeDirectory: home,
            commandRunner: ScriptedCommandRunner(results: [])
        )
        let inventory = try await analyzer.analyze()

        #expect(inventory.items.contains { $0.category == .deviceSupport && $0.url?.standardizedFileURL == watchSupport.standardizedFileURL })
        #expect(inventory.items.contains { $0.category == .deviceSupport && $0.url?.standardizedFileURL == visionSupport.standardizedFileURL })
        let mavenItem = inventory.items.first { $0.url?.standardizedFileURL == mavenRepo.standardizedFileURL }
        #expect(mavenItem?.category == .packageCaches)
        #expect(mavenItem?.recommendation == .review)

        let swiftBuildItem = inventory.items.first { $0.url?.standardizedFileURL == swiftBuild.standardizedFileURL }
        #expect(swiftBuildItem?.category == .projectBuildFolders)
        #expect(swiftBuildItem?.recommendation == .recommended)
        #expect(swiftBuildItem?.requiresOpenFileCheck == true)

        let nodeModulesItem = inventory.items.first { $0.url?.standardizedFileURL == nodeModules.standardizedFileURL }
        #expect(nodeModulesItem?.category == .projectBuildFolders)
        #expect(nodeModulesItem?.recommendation == .review)
        #expect(nodeModulesItem?.requiresOpenFileCheck == true)
    }
}

private struct FixtureCommandRunner: DeveloperToolCommandRunning {
    let output: Data

    func run(executable: URL, arguments: [String]) async throws -> DeveloperToolCommandResult {
        DeveloperToolCommandResult(standardOutput: output)
    }
}

private actor ScriptedCommandRunner: DeveloperToolCommandRunning {
    struct Call: Sendable {
        let executable: URL
        let arguments: [String]
    }

    private var results: [DeveloperToolCommandResult]
    private(set) var calls: [Call] = []

    init(results: [DeveloperToolCommandResult]) {
        self.results = results
    }

    func run(executable: URL, arguments: [String]) async throws -> DeveloperToolCommandResult {
        calls.append(Call(executable: executable, arguments: arguments))
        guard !results.isEmpty else {
            throw DeveloperToolCommandError.unavailable(executable.path)
        }
        return results.removeFirst()
    }
}

private struct FixedToolActivityChecker: DeveloperToolActivityChecking {
    let isRunning: Bool

    func isXcodeRunning() async -> Bool {
        isRunning
    }

    func openFileSnapshot() async -> OpenFileSnapshot? {
        OpenFileSnapshot(paths: ["/unrelated"])
    }
}

private actor SequencedToolActivityChecker: DeveloperToolActivityChecking {
    private var states: [Bool]

    init(states: [Bool]) {
        self.states = states
    }

    func isXcodeRunning() async -> Bool {
        states.isEmpty ? true : states.removeFirst()
    }

    func openFileSnapshot() async -> OpenFileSnapshot? {
        OpenFileSnapshot(paths: ["/unrelated"])
    }
}
