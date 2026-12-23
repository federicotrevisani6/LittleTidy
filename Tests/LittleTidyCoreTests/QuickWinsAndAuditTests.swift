import Foundation
import Testing
@testable import LittleTidyCore

@Suite("Simulator reset")
struct SimulatorResetTests {
    @Test("canResetSimulator allows only available non-active standard Simulator devices")
    func resetEligibilityRules() {
        let policy = DeveloperStoragePolicy()
        let shutdownSim = makeSimulatorItem(udid: "SIM-1", isAvailable: true, decision: policy.decision(for: .simulatorDevices, isAvailable: true, isActive: false))
        let bootedSim = makeSimulatorItem(udid: "SIM-2", isAvailable: true, decision: policy.decision(for: .simulatorDevices, isAvailable: true, isActive: true))
        let unavailableSim = makeSimulatorItem(udid: "SIM-3", isAvailable: false, decision: policy.decision(for: .simulatorDevices, isAvailable: false, isActive: false))
        let xctestClone = DeveloperStorageItem(
            id: "xctest:SIM-4",
            category: .xctestDevices,
            name: "Clone",
            detail: "Shutdown",
            url: nil,
            bytes: 4_096,
            activity: .inactive,
            recoverability: .recreatable,
            cleanupMechanism: .simctl,
            consequence: .temporarySlowdown,
            recommendation: .recommended,
            recommendationReason: "Clone",
            externalIdentifier: "SIM-4",
            isAvailable: true
        )

        #expect(shutdownSim.canResetSimulator == true)
        #expect(bootedSim.canResetSimulator == false)
        #expect(unavailableSim.canResetSimulator == false)
        #expect(xctestClone.canResetSimulator == false)
    }

    @Test("resetSimulatorDevices revalidates state, runs simctl erase, keeps the device, and reports reclaimed bytes")
    func resetsShutdownSimulatorAndMeasuresReclaimedSpace() async throws {
        let root = try TemporaryDirectory().url
        let deviceData = root.appendingPathComponent("DEVICE-RESET/data", isDirectory: true)
        try FileManager.default.createDirectory(at: deviceData, withIntermediateDirectories: true)

        let measurements = SizeSequence([500_000_000, 120_000_000])
        let runner = QuickWinsCommandRunner(routes: [
            "list devices --json": .success(simctlDevicesJSON(udid: "DEVICE-RESET", state: "Shutdown", isAvailable: true, dataPath: deviceData.path)),
            "erase DEVICE-RESET": .success(Data())
        ])
        let executor = DeveloperStorageCleanupExecutor(
            commandRunner: runner,
            activityChecker: QuickWinsActivityChecker(isXcodeRunningValue: false),
            freeSpace: { nil },
            measureDirectoryBytes: { _ in measurements.next() }
        )

        let item = makeSimulatorItem(
            udid: "DEVICE-RESET",
            url: deviceData,
            bytes: 500_000_000,
            isAvailable: true,
            decision: DeveloperStoragePolicy().decision(for: .simulatorDevices, isAvailable: true, isActive: false)
        )
        let result = await executor.resetSimulatorDevices(items: [item])
        let entry = try #require(result.items.first)

        #expect(entry.status == .removed)
        #expect(entry.bytes == 380_000_000)
        #expect(entry.allocatedBytes == 380_000_000)
        #expect(entry.movedToTrash == false)
        #expect(entry.message.contains("simctl erase"))
        #expect(entry.message.contains("Device kept"))
        #expect(FileManager.default.fileExists(atPath: deviceData.path))
        let calls = await runner.calls
        #expect(calls == [
            ["simctl", "list", "devices", "--json"],
            ["simctl", "erase", "DEVICE-RESET"]
        ])
    }

    @Test("resetSimulatorDevices skips a simulator that booted after the scan")
    func skipsSimulatorThatBooted() async throws {
        let runner = QuickWinsCommandRunner(routes: [
            "list devices --json": .success(simctlDevicesJSON(udid: "DEVICE-BOOTED", state: "Booted", isAvailable: true)),
            "erase DEVICE-BOOTED": .success(Data())
        ])
        let executor = DeveloperStorageCleanupExecutor(
            commandRunner: runner,
            activityChecker: QuickWinsActivityChecker(isXcodeRunningValue: false),
            freeSpace: { nil }
        )
        let item = makeSimulatorItem(
            udid: "DEVICE-BOOTED",
            isAvailable: true,
            decision: DeveloperStoragePolicy().decision(for: .simulatorDevices, isAvailable: true, isActive: false)
        )

        let result = await executor.resetSimulatorDevices(items: [item])
        let entry = try #require(result.items.first)

        #expect(entry.status == .skipped)
        #expect(entry.message.contains("no longer safe to reset"))
        #expect(await runner.calls == [["simctl", "list", "devices", "--json"]])
    }

    @Test("resetSimulatorDevices skips an unavailable simulator instead of calling erase")
    func skipsUnavailableSimulator() async throws {
        let runner = QuickWinsCommandRunner(routes: [
            "list devices --json": .success(simctlDevicesJSON(udid: "DEVICE-UNAVAIL", state: "Shutdown", isAvailable: false)),
            "erase DEVICE-UNAVAIL": .success(Data())
        ])
        let executor = DeveloperStorageCleanupExecutor(
            commandRunner: runner,
            activityChecker: QuickWinsActivityChecker(isXcodeRunningValue: false),
            freeSpace: { nil }
        )
        let item = makeSimulatorItem(
            udid: "DEVICE-UNAVAIL",
            isAvailable: true,
            decision: DeveloperStoragePolicy().decision(for: .simulatorDevices, isAvailable: true, isActive: false)
        )

        let result = await executor.resetSimulatorDevices(items: [item])
        let entry = try #require(result.items.first)

        #expect(entry.status == .skipped)
        #expect(entry.message.contains("unavailable"))
        #expect(await runner.calls == [["simctl", "list", "devices", "--json"]])
    }

    @Test("resetSimulatorDevices fails closed when Xcode is open and open-file snapshot is missing or matches")
    func failsClosedWhileXcodeRuns() async throws {
        let root = try TemporaryDirectory().url
        let deviceData = root.appendingPathComponent("DEVICE-OPEN/data", isDirectory: true)
        try FileManager.default.createDirectory(at: deviceData, withIntermediateDirectories: true)
        let resolvedPath = deviceData.resolvingSymlinksInPath().path
        let item = makeSimulatorItem(
            udid: "DEVICE-OPEN",
            url: deviceData,
            isAvailable: true,
            decision: DeveloperStoragePolicy().decision(for: .simulatorDevices, isAvailable: true, isActive: false)
        )

        let runnerNil = QuickWinsCommandRunner(routes: [:])
        let nilSnapshotResult = await DeveloperStorageCleanupExecutor(
            commandRunner: runnerNil,
            activityChecker: QuickWinsActivityChecker(isXcodeRunningValue: true, snapshot: nil),
            freeSpace: { nil }
        ).resetSimulatorDevices(items: [item])
        #expect(nilSnapshotResult.items.first?.status == .skipped)
        #expect(await runnerNil.calls.isEmpty)

        let lsofData = Data("p777\ncSimulator\nn\(resolvedPath)/Library/Caches/app.db\n".utf8)
        let runnerOpen = QuickWinsCommandRunner(routes: [:])
        let openResult = await DeveloperStorageCleanupExecutor(
            commandRunner: runnerOpen,
            activityChecker: QuickWinsActivityChecker(isXcodeRunningValue: true, snapshot: OpenFileSnapshot(lsofOutput: lsofData)),
            freeSpace: { nil }
        ).resetSimulatorDevices(items: [item])
        let openEntry = try #require(openResult.items.first)
        #expect(openEntry.status == .skipped)
        #expect(openEntry.message.contains("Simulator (PID 777)"))
        #expect(await runnerOpen.calls.isEmpty)
    }

    private func makeSimulatorItem(
        udid: String,
        url: URL? = nil,
        bytes: Int64 = 100_000,
        isAvailable: Bool,
        decision: DeveloperStorageDecision
    ) -> DeveloperStorageItem {
        DeveloperStorageItem(
            id: "simulator-device:\(udid)",
            category: .simulatorDevices,
            name: "iPhone 16 Pro (iOS 18.4)",
            detail: "Shutdown",
            url: url,
            bytes: bytes,
            activity: decision.activity,
            recoverability: decision.recoverability,
            cleanupMechanism: decision.mechanism,
            consequence: decision.consequence,
            recommendation: decision.recommendation,
            recommendationReason: decision.reason,
            externalIdentifier: udid,
            isAvailable: isAvailable
        )
    }

    private func simctlDevicesJSON(udid: String, state: String, isAvailable: Bool, dataPath: String = "/tmp/sim") -> Data {
        Data(
            """
            {
              "devices": {
                "com.apple.CoreSimulator.SimRuntime.iOS-18-4": [
                  {
                    "name": "iPhone 16 Pro",
                    "udid": "\(udid)",
                    "state": "\(state)",
                    "isAvailable": \(isAvailable ? "true" : "false"),
                    "dataPath": "\(dataPath)"
                  }
                ]
              },
              "runtimes": []
            }
            """.utf8
        )
    }
}

@Suite("Open-file process tracking and activity checker")
struct ActivityCheckerAuditTests {
    @Test("a tool that writes more errors than a pipe holds still finishes", .timeLimit(.minutes(1)))
    func largeStandardErrorDoesNotBlock() async throws {
        // perl writes to stderr first, then to stdout, as a noisy tool would.
        let result = try await DeveloperToolCommandClient().run(
            executable: URL(fileURLWithPath: "/usr/bin/perl"),
            arguments: ["-e", "print STDERR 'e' x 1_000_000; print 'o' x 1_000_000;"]
        )
        #expect(result.standardError.count == 1_000_000)
        #expect(result.standardOutput.count == 1_000_000)
    }

    @Test("cancelling the task stops the tool", .timeLimit(.minutes(1)))
    func cancellationStopsTool() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let task = Task {
            try await DeveloperToolCommandClient().run(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"])
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.now - start < .seconds(10))
    }

    @Test("OpenFileSnapshot parses lsof -F pcn with processes and remains compatible with -F n")
    func parsesLsofProcessesAndLegacyFormat() {
        let pcn = Data("""
        p4120
        cclaude
        n/Users/me/.claude/cache/index.db
        n/Users/me/.claude/cache/lock
        p8001
        cnode
        n/Users/me/.claude/cache/mcp.sock
        n/Users/me/other/file.txt
        """.utf8)
        let snapshot = OpenFileSnapshot(lsofOutput: pcn)
        let cacheURL = URL(fileURLWithPath: "/Users/me/.claude/cache")

        #expect(snapshot.containsPath(within: cacheURL))
        #expect(snapshot.processes(within: cacheURL) == [
            OpenFileProcess(pid: 4120, command: "claude"),
            OpenFileProcess(pid: 8001, command: "node")
        ])

        let legacy = OpenFileSnapshot(lsofOutput: Data("n/Users/me/.claude/cache/index.db\n".utf8))
        #expect(legacy.containsPath(within: cacheURL))
        #expect(legacy.processes(within: cacheURL).isEmpty)
    }

    @Test("DeveloperToolActivityChecker fails closed on pgrep errors and empty lsof output")
    func activityCheckerFailClosedBehavior() async {
        let notRunningRunner = QuickWinsCommandRunner(routes: [
            "-x Xcode": .failure(DeveloperToolCommandError.failed(executable: "/usr/bin/pgrep", exitCode: 1, message: "")),
            "-x Mail": .failure(DeveloperToolCommandError.failed(executable: "/usr/bin/pgrep", exitCode: 2, message: "error")),
            "-x xcodebuild": .success(Data("1234\n".utf8)),
            "-F pcn": .success(Data())
        ])
        let checker = DeveloperToolActivityChecker(commandRunner: notRunningRunner)

        #expect(await checker.isXcodeRunning() == false)
        #expect(await checker.isMailRunning() == true)
        #expect(await checker.isXcodebuildRunning() == true)
        #expect(await checker.openFileSnapshot() == nil)

        let liveLsofRunner = QuickWinsCommandRunner(routes: [
            "-F pcn": .success(Data("p55\ncclaude\nn/tmp/file\n".utf8))
        ])
        let liveSnapshot = await DeveloperToolActivityChecker(commandRunner: liveLsofRunner).openFileSnapshot()
        #expect(liveSnapshot?.processes(within: URL(fileURLWithPath: "/tmp")) == [OpenFileProcess(pid: 55, command: "claude")])
    }

    @Test("executor includes blocking process name and PID when an AI item has open files")
    func executorReportsBlockingProcess() async throws {
        let root = try TemporaryDirectory().url
        let cacheDir = root.appendingPathComponent(".claude/cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 1_024).write(to: cacheDir.appendingPathComponent("a.bin"))

        let resolved = cacheDir.resolvingSymlinksInPath().path
        let snapshot = OpenFileSnapshot(lsofOutput: Data("p4120\ncclaude\nn\(resolved)/a.bin\n".utf8))
        let decision = DeveloperStoragePolicy().decision(for: .aiCaches)
        let item = DeveloperStorageItem(
            id: "path:\(cacheDir.path)",
            category: .aiCaches,
            name: "Claude Code Cache",
            detail: "",
            url: cacheDir,
            bytes: 1_024,
            activity: decision.activity,
            recoverability: decision.recoverability,
            cleanupMechanism: decision.mechanism,
            consequence: decision.consequence,
            recommendation: decision.recommendation,
            recommendationReason: decision.reason
        )

        let result = await DeveloperStorageCleanupExecutor(
            activityChecker: QuickWinsActivityChecker(isXcodeRunningValue: false, snapshot: snapshot),
            freeSpace: { nil }
        ).execute(items: [item])
        let entry = try #require(result.items.first)

        #expect(entry.status == .skipped)
        #expect(entry.message.contains("claude (PID 4120)"))
        #expect(FileManager.default.fileExists(atPath: cacheDir.path))
    }
}

@Suite("Homebrew autoremove and execution")
struct HomebrewAutoremoveTests {
    @Test("parseAutoremoveFormulae reads formula lines and ignores headers and prose")
    func parsesAutoremoveFormulae() {
        let output = Data("""
        ==> Would autoremove 3 unneeded formulae:
        libpng
        openssl@1.1
        xz
        ==> Next section
        ignored-formula
        """.utf8)
        #expect(HomebrewCleanup.parseAutoremoveFormulae(output) == ["libpng", "openssl@1.1", "xz"])
        #expect(HomebrewCleanup.parseAutoremoveFormulae(Data("Nothing to autoremove.\n".utf8)).isEmpty)
    }

    @Test("analyzer surfaces unused Homebrew dependencies as review-tier with Cellar size and excludes them from Clean All Safe")
    func inventoriesHomebrewAutoremoveAsReview() async throws {
        let home = try TemporaryDirectory().url
        let prefix = home.appendingPathComponent("homebrew", isDirectory: true)
        let binDir = prefix.appendingPathComponent("bin", isDirectory: true)
        let cellarFoo = prefix.appendingPathComponent("Cellar/libfoo/1.0", isDirectory: true)
        let cellarBar = prefix.appendingPathComponent("Cellar/libbar/2.0", isDirectory: true)
        for dir in [binDir, cellarFoo, cellarBar] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data(repeating: 1, count: 16_384).write(to: cellarFoo.appendingPathComponent("lib.a"))
        try Data(repeating: 2, count: 8_192).write(to: cellarBar.appendingPathComponent("lib.a"))

        let brew = binDir.appendingPathComponent("brew")
        FileManager.default.createFile(atPath: brew.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])

        let brewRunner = QuickWinsCommandRunner(routes: [
            "cleanup --dry-run": .success(Data()),
            "autoremove --dry-run": .success(Data("==> Would autoremove 2 unneeded formulae:\nlibfoo\nlibbar\n".utf8))
        ])

        let inventory = try await DeveloperStorageAnalyzer(
            homeDirectory: home,
            commandRunner: QuickWinsCommandRunner(routes: [:]),
            agentTemporaryRoot: home.appendingPathComponent("agent-tmp"),
            homebrewExecutables: [brew],
            homebrewRunner: brewRunner
        ).analyze()

        let item = try #require(inventory.items.first { $0.cleanupMechanism == .homebrewAutoremove })
        #expect(item.recommendation == .review)
        #expect(item.isUserSelectable == true)
        #expect(item.isIrreversibleCleanup == true)
        #expect(item.xcodeActivityRule == .independent)
        #expect(item.bytes > 0)
        #expect(item.detail.contains("libfoo"))
        #expect(item.detail.contains("libbar"))

        // Review items are never auto-included in Smart Care's "Clean all safe".
        let safePlan = SmartCareCleanPlanner.plan(from: inventory.items, xcodeIsRunning: false)
        #expect(!safePlan.items.contains { $0.id == item.id })
    }

    @Test("executor runs brew cleanup and brew autoremove through brew and reports failures")
    func executesHomebrewCleanupAndAutoremove() async throws {
        let root = try TemporaryDirectory().url
        let fakeBrew = root.appendingPathComponent("brew")
        FileManager.default.createFile(atPath: fakeBrew.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])

        let runner = QuickWinsCommandRunner(routes: [
            "cleanup -s --prune=all": .success(Data("==> This operation has freed approximately 256MB of disk space.\n".utf8)),
            "autoremove": .success(Data("==> Autoremoving 2 unneeded formulae:\nlibfoo\nlibbar\n".utf8))
        ])

        let cleanupDecision = DeveloperStoragePolicy().homebrewCleanupDecision()
        let autoremoveDecision = DeveloperStoragePolicy().homebrewAutoremoveDecision()
        let cleanupItem = DeveloperStorageItem(
            id: "homebrew-cleanup:\(fakeBrew.path)", category: .packageCaches, name: "Homebrew Cleanup", detail: "",
            url: nil, bytes: 300_000_000, activity: cleanupDecision.activity, recoverability: cleanupDecision.recoverability,
            cleanupMechanism: cleanupDecision.mechanism, consequence: cleanupDecision.consequence,
            recommendation: cleanupDecision.recommendation, recommendationReason: cleanupDecision.reason,
            externalIdentifier: fakeBrew.path
        )
        let autoremoveItem = DeveloperStorageItem(
            id: "homebrew-autoremove:\(fakeBrew.path)", category: .packageCaches, name: "Homebrew Unused Dependencies", detail: "",
            url: nil, bytes: 50_000_000, activity: autoremoveDecision.activity, recoverability: autoremoveDecision.recoverability,
            cleanupMechanism: autoremoveDecision.mechanism, consequence: autoremoveDecision.consequence,
            recommendation: autoremoveDecision.recommendation, recommendationReason: autoremoveDecision.reason,
            externalIdentifier: fakeBrew.path
        )

        let executor = DeveloperStorageCleanupExecutor(
            activityChecker: QuickWinsActivityChecker(isXcodeRunningValue: true),
            homebrewRunner: runner,
            freeSpace: { nil },
            validateHomebrewExecutable: { $0 == fakeBrew.path }
        )
        let result = await executor.execute(items: [cleanupItem, autoremoveItem])

        #expect(result.items.count == 2)
        #expect(result.items[0].status == .removed)
        #expect(result.items[0].bytes == 256 * 1_048_576)
        #expect(result.items[1].status == .removed)
        #expect(result.items[1].message.contains("brew autoremove"))
        #expect(await runner.calls == [HomebrewCleanup.cleanupArguments, HomebrewCleanup.autoremoveArguments])

        // Default validator still rejects non-standard executables.
        let defaultResult = await DeveloperStorageCleanupExecutor(
            activityChecker: QuickWinsActivityChecker(isXcodeRunningValue: false),
            homebrewRunner: runner,
            freeSpace: { nil }
        ).execute(items: [autoremoveItem])
        #expect(defaultResult.items.first?.status == .skipped)
    }
}

@Suite("Claude deep cleanup and safety")
struct ClaudeDeepCleanupTests {
    @Test("old Claude Code binaries are recommended only when active symlink confirms another version")
    func inventoriesOldClaudeBinaryVersionsFailClosed() async throws {
        let home = try TemporaryDirectory().url
        let versionsDir = home.appendingPathComponent(".local/share/claude/versions", isDirectory: true)
        let binDir = home.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: versionsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)

        let oldBinary = versionsDir.appendingPathComponent("2.1.330")
        let activeBinary = versionsDir.appendingPathComponent("2.1.332")
        try Data(repeating: 1, count: 16_384).write(to: oldBinary)
        try Data(repeating: 2, count: 16_384).write(to: activeBinary)

        // Without ~/.local/bin/claude symlink, fail closed: list neither binary.
        let analyzer = DeveloperStorageAnalyzer(
            homeDirectory: home,
            commandRunner: QuickWinsCommandRunner(routes: [:]),
            agentTemporaryRoot: home.appendingPathComponent("agent-tmp"),
            homebrewExecutables: []
        )
        let beforeLink = try await analyzer.analyze()
        #expect(!beforeLink.items.contains { $0.name.contains("Claude Code Old Version") })

        // Create symlink pointing to active version 2.1.332.
        let link = binDir.appendingPathComponent("claude")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: activeBinary)

        let afterLink = try await analyzer.analyze()
        let oldItems = afterLink.items.filter { $0.name.contains("Claude Code Old Version") }
        #expect(oldItems.count == 1)
        let oldItem = try #require(oldItems.first)
        #expect(oldItem.url?.lastPathComponent == "2.1.330")
        #expect(oldItem.recommendation == .recommended)
        #expect(oldItem.category == .aiCaches)
        #expect(oldItem.requiresOpenFileCheck == true)
        #expect(oldItem.xcodeActivityRule == .independent)
        #expect(oldItem.detail.contains("2.1.332"))
        // Active binary must never be listed.
        #expect(!afterLink.items.contains { $0.url?.lastPathComponent == "2.1.332" })
    }

    @Test("Claude caches, file-history, and per-project folders are tiered properly while settings and skills stay untouched")
    func inventoriesGranularClaudeDataWithoutTouchingConfig() async throws {
        let home = try TemporaryDirectory().url
        let claudeRoot = home.appendingPathComponent(".claude", isDirectory: true)
        let dirs = [
            ".claude/downloads",
            ".claude/shell-snapshots",
            ".claude/paste-cache",
            ".claude/telemetry",
            ".claude/file-history/session-a",
            ".claude/projects/-Users-me-Alpha",
            ".claude/projects/-Users-me-Beta",
            ".claude/skills/my-skill",
            ".claude/agents",
            ".claude/plugins"
        ]
        for rel in dirs {
            let dir = home.appendingPathComponent(rel, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(repeating: 1, count: 8_192).write(to: dir.appendingPathComponent("data.bin"))
        }
        try Data("{}".utf8).write(to: claudeRoot.appendingPathComponent("settings.json"))
        try Data("# Rules".utf8).write(to: claudeRoot.appendingPathComponent("CLAUDE.md"))
        try Data("{}".utf8).write(to: claudeRoot.appendingPathComponent("history.jsonl"))

        let inventory = try await DeveloperStorageAnalyzer(
            homeDirectory: home,
            commandRunner: QuickWinsCommandRunner(routes: [:]),
            agentTemporaryRoot: home.appendingPathComponent("agent-tmp"),
            homebrewExecutables: []
        ).analyze()

        for cacheName in ["Claude Code Downloads", "Claude Code Shell Snapshots", "Claude Code Paste Cache", "Claude Code Telemetry Cache"] {
            let item = try #require(inventory.items.first { $0.name == cacheName })
            #expect(item.recommendation == .recommended)
            #expect(item.requiresOpenFileCheck == true)
            #expect(item.xcodeActivityRule == .independent)
        }

        let fileHistory = try #require(inventory.items.first { $0.name == "Claude Code File History" })
        #expect(fileHistory.recommendation == .review)
        #expect(fileHistory.requiresOpenFileCheck == true)
        #expect(fileHistory.xcodeActivityRule == .independent)

        let projectItems = inventory.items.filter { $0.name.hasPrefix("Claude Project · ") }
        #expect(projectItems.count == 2)
        #expect(projectItems.allSatisfy {
            $0.recommendation == .review
                && $0.requiresOpenFileCheck == true
                && $0.xcodeActivityRule == .independent
        })

        // Settings, rules, history, skills, agents, and plugins must NEVER be listed.
        let paths = inventory.items.compactMap { $0.url?.path }
        for protected in ["settings.json", "CLAUDE.md", "history.jsonl", "/skills", "/agents", "/plugins"] {
            #expect(!paths.contains { $0.contains(protected) })
        }
    }
}

@Suite("Trash plan system app invariant")
struct TrashPlanAuditTests {
    @Test("TrashPlanBuilder blocks apps inside /System/Applications")
    func blocksSystemApps() {
        let systemRoot = URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        let safari = systemRoot.appendingPathComponent("Safari.app", isDirectory: true)
        let item = TrashPlanItem(sourceURL: safari, bytes: 1024, category: .unusedApp, reason: "Unused")

        #expect(throws: TrashPlanError.systemAppBlocked(safari)) {
            _ = try TrashPlanBuilder().buildPlan(
                items: [item],
                approvedRoots: [systemRoot]
            )
        }
    }
}

// MARK: - Helpers

private actor QuickWinsCommandRunner: DeveloperToolCommandRunning {
    enum Outcome: Sendable {
        case success(Data)
        case failure(any Error)
    }

    private let routes: [(String, Outcome)]
    private(set) var calls: [[String]] = []

    init(routes: KeyValuePairs<String, Outcome>) {
        self.routes = routes.map { ($0.key, $0.value) }
    }

    func run(executable: URL, arguments: [String]) async throws -> DeveloperToolCommandResult {
        calls.append(arguments)
        let joined = arguments.joined(separator: " ")
        guard let outcome = routes.first(where: { joined.contains($0.0) })?.1 else {
            throw DeveloperToolCommandError.unavailable(executable.path)
        }
        switch outcome {
        case .success(let data): return DeveloperToolCommandResult(standardOutput: data)
        case .failure(let error): throw error
        }
    }
}

private struct QuickWinsActivityChecker: DeveloperToolActivityChecking {
    let isXcodeRunningValue: Bool
    var snapshot: OpenFileSnapshot? = OpenFileSnapshot(paths: ["/unrelated"])
    var xcodebuildRunning = false

    func isXcodeRunning() async -> Bool { isXcodeRunningValue }
    func openFileSnapshot() async -> OpenFileSnapshot? { snapshot }
    func isXcodebuildRunning() async -> Bool { xcodebuildRunning }
}

private final class SizeSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64]

    init(_ values: [Int64]) {
        self.values = values
    }

    func next() -> Int64? {
        lock.lock(); defer { lock.unlock() }
        return values.isEmpty ? nil : values.removeFirst()
    }
}
