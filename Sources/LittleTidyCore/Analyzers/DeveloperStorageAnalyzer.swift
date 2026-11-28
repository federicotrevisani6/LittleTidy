import Darwin
import Foundation

public actor DeveloperStorageAnalyzer {
    private let fileManager: FileManager
    private let homeDirectory: URL
    private let commandRunner: any DeveloperToolCommandRunning
    private let policy: DeveloperStoragePolicy
    private let agentTemporaryRoot: URL
    private let homebrewExecutables: [URL]
    private let homebrewRunner: any DeveloperToolCommandRunning
    private let reclaimEstimator: APFSReclaimEstimator
    private let sessionRegistry: ClaudeSessionRegistry
    private let projectRoots: [URL]?
    private let now: @Sendable () -> Date

    public init(
        fileManager: FileManager = .default,
        homeDirectory: URL? = nil,
        commandRunner: any DeveloperToolCommandRunning = DeveloperToolCommandClient(),
        policy: DeveloperStoragePolicy = DeveloperStoragePolicy(),
        agentTemporaryRoot: URL? = nil,
        homebrewExecutables: [URL] = HomebrewCleanup.knownExecutables,
        homebrewRunner: any DeveloperToolCommandRunning = BoundedCommandRunner(timeout: 120, environment: HomebrewCleanup.environment),
        reclaimEstimator: APFSReclaimEstimator = APFSReclaimEstimator(),
        sessionRegistry: ClaudeSessionRegistry? = nil,
        projectRoots: [URL]? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.fileManager = fileManager
        self.homeDirectory = homeDirectory ?? fileManager.homeDirectoryForCurrentUser
        self.commandRunner = commandRunner
        self.policy = policy
        self.agentTemporaryRoot = agentTemporaryRoot ?? URL(fileURLWithPath: "/private/tmp/claude-\(getuid())", isDirectory: true)
        self.homebrewExecutables = homebrewExecutables
        self.homebrewRunner = homebrewRunner
        self.reclaimEstimator = reclaimEstimator
        self.sessionRegistry = sessionRegistry ?? ClaudeSessionRegistry(homeDirectory: homeDirectory ?? fileManager.homeDirectoryForCurrentUser)
        self.projectRoots = projectRoots
        self.now = now
    }

    public func analyze() async throws -> DeveloperStorageInventory {
        var items: [DeveloperStorageItem] = []
        var issues: [DeveloperStorageAccessIssue] = []

        // brew cleanup/autoremove dry runs take seconds, so they run detached,
        // in parallel with the filesystem measurements, and are awaited last.
        let brew = homebrewExecutables.first { fileManager.isExecutableFile(atPath: $0.path) }
        let runner = homebrewRunner
        let homebrewDryRun = brew.map { brew in
            Task.detached(priority: .utility) {
                try await runner.run(executable: brew, arguments: HomebrewCleanup.dryRunArguments)
            }
        }
        let homebrewAutoremoveDryRun = brew.map { brew in
            Task.detached(priority: .utility) {
                try await runner.run(executable: brew, arguments: HomebrewCleanup.autoremoveDryRunArguments)
            }
        }
        defer {
            homebrewDryRun?.cancel()
            homebrewAutoremoveDryRun?.cancel()
        }

        let developerRoot = homeDirectory.appendingPathComponent("Library/Developer", isDirectory: true)
        let xcodeRoot = developerRoot.appendingPathComponent("Xcode", isDirectory: true)

        appendDerivedDataProjects(
            of: xcodeRoot.appendingPathComponent("DerivedData", isDirectory: true),
            items: &items,
            issues: &issues
        )
        let deviceSupportFolderNames = [
            "iOS DeviceSupport",
            "watchOS DeviceSupport",
            "tvOS DeviceSupport",
            "visionOS DeviceSupport",
            "macOS DeviceSupport",
            "CoreDeviceData"
        ]
        for folderName in deviceSupportFolderNames {
            appendChildren(
                of: xcodeRoot.appendingPathComponent(folderName, isDirectory: true),
                category: .deviceSupport,
                items: &items,
                issues: &issues
            )
        }
        appendArchiveChildren(
            of: xcodeRoot.appendingPathComponent("Archives", isDirectory: true),
            items: &items,
            issues: &issues
        )
        await appendXCTestDevices(
            developerRoot.appendingPathComponent("XCTestDevices", isDirectory: true),
            items: &items,
            issues: &issues
        )

        // Package Manager & Build Tool Caches
        let packageCacheLocations: [(path: String, name: String, detail: String)] = [
            ("Library/Caches/org.swift.swiftpm", "SwiftPM Package Cache", "Cloned repositories and package manifests"),
            (".swiftpm/cache", "SwiftPM Binary Cache", "Precompiled binary targets and artifacts"),
            ("Library/Caches/CocoaPods", "CocoaPods Cache", "Cached pod specifications and downloads"),
            ("Library/Caches/Carthage", "Carthage Cache", "Binary frameworks and dependency cache"),
            ("Library/Caches/org.carthage.CarthageKit", "CarthageKit Cache", "Downloaded binary frameworks and dependency archives"),
            (".npm/_cacache", "npm Cache", "Content-addressable npm tarball cache"),
            (".yarn/cache", "Yarn Cache", "Cached Yarn package archives"),
            (".cache/yarn", "Yarn Global Cache", "Cached Yarn package archives"),
            ("Library/Caches/Yarn", "Yarn Library Cache", "Cached Yarn package archives"),
            ("Library/pnpm/store", "pnpm Content-Addressable Store", "Hard-linked Node package store"),
            (".local/share/pnpm/store", "pnpm Local Store", "Hard-linked Node package store"),
            (".bun/install/cache", "Bun Package Cache", "Downloaded Bun package tarballs"),
            ("Library/Caches/deno", "Deno Cache", "Compiled TypeScript modules and remote dependencies"),
            (".cache/deno", "Deno Dot-Cache", "Compiled TypeScript modules and remote dependencies"),
            ("Library/Caches/turbo", "Turborepo Cache", "Cached monorepo build outputs"),
            (".cache/turbo", "Turborepo Dot-Cache", "Cached monorepo build outputs"),
            (".cache/pip", "pip Cache", "Downloaded Python wheels and source distributions"),
            ("Library/Caches/pip", "pip Library Cache", "Downloaded Python wheels and source distributions"),
            (".cache/uv", "uv Cache", "Cached Python wheels and unzipped environments"),
            ("Library/Caches/uv", "uv Library Cache", "Cached Python wheels and unzipped environments"),
            ("Library/Caches/pypoetry", "Poetry Cache", "Cached Python virtualenvs and wheels"),
            (".cache/pypoetry", "Poetry Dot-Cache", "Cached Python virtualenvs and wheels"),
            ("Library/Caches/pdm", "PDM Cache", "Cached Python packages and wheels"),
            (".cache/pdm", "PDM Dot-Cache", "Cached Python packages and wheels"),
            ("Library/Caches/pipenv", "Pipenv Cache", "Cached Python wheels and resolver metadata"),
            (".cache/pipenv", "Pipenv Dot-Cache", "Cached Python wheels and resolver metadata"),
            (".conda/pkgs", "Conda Package Cache", "Downloaded Conda package tarballs"),
            ("miniconda3/pkgs", "Miniconda Package Cache", "Downloaded Conda package tarballs"),
            ("anaconda3/pkgs", "Anaconda Package Cache", "Downloaded Conda package tarballs"),
            ("miniforge3/pkgs", "Miniforge Package Cache", "Downloaded Conda package tarballs"),
            (".cargo/registry/cache", "Cargo Registry Cache", "Downloaded Rust crate archives (.crate)"),
            (".cargo/git/db", "Cargo Git Database", "Cloned Git dependencies for Cargo"),
            ("go/pkg/mod/cache", "Go Module Cache", "Downloaded Go module archives and checksums"),
            ("Library/Caches/go-build", "Go Build Cache", "Compiled Go package object cache"),
            (".gradle/caches", "Gradle Global Cache", "Downloaded artifacts and task outputs"),
            (".gradle/wrapper/dists", "Gradle Wrapper Distributions", "Downloaded Gradle runtime distributions"),
            ("Library/Caches/Coursier", "Coursier JVM Cache", "Downloaded Scala and JVM artifacts"),
            (".ivy2/cache", "Ivy2 Cache", "Downloaded JVM artifacts and metadata"),
            ("Library/Caches/composer", "Composer Cache", "Downloaded PHP package archives"),
            (".composer/cache", "Composer Home Cache", "Downloaded PHP package archives"),
            ("Library/Caches/gem", "RubyGems Cache", "Downloaded Ruby gem packages"),
            (".bundle/cache", "Bundler Cache", "Cached Ruby gem archives"),
            (".pub-cache", "Dart & Flutter Pub Cache", "Downloaded pub.dev packages"),
            ("Library/Caches/flutter", "Flutter Tool Cache", "Cached Flutter artifacts"),
            (".nuget/packages", "NuGet Global Packages", "Downloaded .NET NuGet packages"),
            (".local/share/NuGet/v3-cache", "NuGet HTTP Cache", "NuGet V3 API response cache"),
            ("Library/Caches/bazel", "Bazel Cache", "Bazel action and repository cache"),
            (".cache/bazel", "Bazel Dot-Cache", "Bazel action and repository cache"),
            (".tuist/Cache", "Tuist Binary Cache", "Cached Tuist precompiled frameworks"),
            ("Library/Caches/tuist", "Tuist Library Cache", "Cached Tuist artifacts"),
            ("Library/Caches/ccache", "ccache Compiler Cache", "Cached C/C++ compilation objects"),
            (".cache/ccache", "ccache Dot-Cache", "Cached C/C++ compilation objects"),
            ("Library/Caches/Mozilla.sccache", "sccache Compiler Cache", "Cached Rust and C/C++ compilation objects"),
            (".cache/vcpkg", "vcpkg Archive Cache", "Cached C/C++ port archives"),
            (".conan2/p/b", "Conan Build Cache", "Compiled C/C++ package binaries"),
            (".terraform.d/plugin-cache", "Terraform Provider Cache", "Shared Terraform provider binaries"),
            ("Library/Caches/helm", "Helm Chart Cache", "Downloaded Kubernetes Helm charts"),
            (".kube/cache", "Kubernetes Discovery Cache", "kubectl API discovery cache"),
            (".kube/http-cache", "Kubernetes HTTP Cache", "kubectl HTTP response cache")
        ]
        for location in packageCacheLocations {
            try Task.checkCancellation()
            await Task.yield()
            appendDirectory(
                homeDirectory.appendingPathComponent(location.path, isDirectory: true),
                category: .packageCaches,
                name: location.name,
                detail: location.detail,
                items: &items,
                issues: &issues
            )
        }

        // Package and browser-automation caches that require review before removal
        let reviewPackageCacheLocations: [(path: String, name: String, detail: String, reason: String)] = [
            (".m2/repository", "Maven Local Repository", "Downloaded JARs and locally installed Maven artifacts (~/.m2/repository)", "Contains downloaded Maven dependencies and any local mvn install artifacts. Review before moving to Trash."),
            ("Library/Caches/ms-playwright", "Playwright Browser Binaries", "Downloaded Chromium, Firefox, and WebKit test browsers", "Removing Playwright browser binaries requires running npx playwright install before the next browser test."),
            ("Library/Caches/Cypress", "Cypress Test Runner Binaries", "Downloaded Cypress desktop application binaries", "Removing Cypress binaries requires redownloading them before running Cypress tests."),
            (".cache/puppeteer", "Puppeteer Browser Binaries", "Downloaded headless Chrome binaries for Puppeteer", "Removing Puppeteer browsers requires redownloading them when needed.")
        ]
        for location in reviewPackageCacheLocations {
            try Task.checkCancellation()
            await Task.yield()
            let url = homeDirectory.appendingPathComponent(location.path, isDirectory: true)
            guard fileManager.fileExists(atPath: url.path) else { continue }
            let decision = policy.reinstallablePackageCacheDecision(reason: location.reason)
            items.append(makeItem(
                id: "path:\(url.standardizedFileURL.path)",
                category: .packageCaches,
                name: location.name,
                detail: location.detail,
                url: url,
                externalIdentifier: nil,
                isAvailable: true,
                decision: decision,
                issues: &issues
            ))
        }

        // Android Virtual Devices
        appendAndroidAVDChildren(
            of: homeDirectory.appendingPathComponent(".android/avd", isDirectory: true),
            items: &items,
            issues: &issues
        )

        // AI models. These are large and redownloadable, but never preselected.
        let userAppSupport = homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
        let dotCache = homeDirectory.appendingPathComponent(".cache", isDirectory: true)

        appendDirectory(
            homeDirectory.appendingPathComponent(".ollama/models", isDirectory: true),
            category: .aiModelsAndAgents,
            name: "Ollama Models & Blobs",
            detail: "Local LLM weights and layers (~/.ollama/models)",
            items: &items,
            issues: &issues
        )
        appendDirectory(
            dotCache.appendingPathComponent("huggingface/hub", isDirectory: true),
            category: .aiModelsAndAgents,
            name: "Hugging Face Hub Models",
            detail: "Downloaded model weights and snapshot files",
            items: &items,
            issues: &issues
        )
        appendDirectory(
            dotCache.appendingPathComponent("torch/hub", isDirectory: true),
            category: .aiModelsAndAgents,
            name: "PyTorch Model Hub",
            detail: "Pretrained weights and checkpoints",
            items: &items,
            issues: &issues
        )
        appendDirectory(
            dotCache.appendingPathComponent("mlx", isDirectory: true),
            category: .aiModelsAndAgents,
            name: "MLX Model Cache",
            detail: "Apple Silicon optimized local model weights",
            items: &items,
            issues: &issues
        )
        appendDirectory(
            userAppSupport.appendingPathComponent("LM Studio/models", isDirectory: true),
            category: .aiModelsAndAgents,
            name: "LM Studio Models",
            detail: "Downloaded GGUF models",
            items: &items,
            issues: &issues
        )
        appendDirectory(
            userAppSupport.appendingPathComponent("jan/models", isDirectory: true),
            category: .aiModelsAndAgents,
            name: "Jan AI Local Models",
            detail: "Downloaded local models and engine binaries",
            items: &items,
            issues: &issues
        )
        appendDirectory(
            dotCache.appendingPathComponent("whisper", isDirectory: true),
            category: .aiModelsAndAgents,
            name: "OpenAI Whisper Models",
            detail: "Downloaded speech-to-text model weights",
            items: &items,
            issues: &issues
        )
        appendDirectory(
            dotCache.appendingPathComponent("clip", isDirectory: true),
            category: .aiModelsAndAgents,
            name: "CLIP Vision Models",
            detail: "Downloaded multimodal embedding weights",
            items: &items,
            issues: &issues
        )
        appendDirectory(
            homeDirectory.appendingPathComponent("Library/Caches/llama.cpp", isDirectory: true),
            category: .aiModelsAndAgents,
            name: "llama.cpp Model Cache",
            detail: "Cached GGUF model files",
            items: &items,
            issues: &issues
        )

        // AI and IDE caches and logs. Keep exact paths so settings, credentials, and
        // memory files in the same product roots are never cleanup candidates.
        let aiCacheLocations: [(path: String, name: String, detail: String)] = [
            (".claude/cache", "Claude Code Cache", "Downloaded and generated cache data"),
            (".claude/debug", "Claude Code Debug Logs", "Regenerable diagnostic logs"),
            (".claude/downloads", "Claude Code Downloads", "Temporary downloads created by Claude Code"),
            (".claude/shell-snapshots", "Claude Code Shell Snapshots", "Cached shell environment snapshots regenerated on launch"),
            (".claude/paste-cache", "Claude Code Paste Cache", "Temporary cached clipboard snippets"),
            (".claude/telemetry", "Claude Code Telemetry Cache", "Local diagnostic telemetry files"),
            ("Library/Caches/claude-cli-nodejs", "Claude CLI Node Cache", "Regenerable CLI cache"),
            ("Library/Application Support/Claude/Cache", "Claude Desktop Cache", "Regenerable application cache"),
            ("Library/Application Support/Claude/Code Cache", "Claude Desktop Code Cache", "Regenerable code cache"),
            ("Library/Application Support/Claude/GPUCache", "Claude Desktop GPU Cache", "Regenerable GPU cache"),
            ("Library/Application Support/Claude/DawnWebGPUCache", "Claude Desktop WebGPU Cache", "Regenerable graphics cache"),
            ("Library/Application Support/Claude/DawnGraphiteCache", "Claude Desktop Graphics Cache", "Regenerable graphics cache"),
            ("Library/Application Support/Claude/logs", "Claude Desktop Logs", "Regenerable diagnostic logs"),
            ("Library/Application Support/Claude/Crashpad", "Claude Desktop Crash Reports", "Generated crash reports"),
            ("Library/Logs/Claude", "Claude System Logs", "Regenerable MCP and desktop logs"),
            (".codex/log", "Codex Logs", "Regenerable local diagnostic logs"),
            (".codex/tmp", "Codex Temporary Data", "Temporary agent files"),
            ("Library/Application Support/Cursor/Cache", "Cursor Cache", "Regenerable application cache"),
            ("Library/Application Support/Cursor/Code Cache", "Cursor Code Cache", "Regenerable code cache"),
            ("Library/Application Support/Cursor/GPUCache", "Cursor GPU Cache", "Regenerable GPU cache"),
            ("Library/Application Support/Cursor/DawnWebGPUCache", "Cursor WebGPU Cache", "Regenerable graphics cache"),
            ("Library/Application Support/Cursor/DawnGraphiteCache", "Cursor Graphics Cache", "Regenerable graphics cache"),
            ("Library/Application Support/Cursor/CachedData", "Cursor Cached Data", "Regenerable editor data"),
            ("Library/Application Support/Cursor/CachedExtensionVSIXs", "Cursor Extension Package Cache", "Downloaded VSIX extension installers"),
            ("Library/Application Support/Cursor/logs", "Cursor Logs", "Regenerable diagnostic logs"),
            ("Library/Application Support/Cursor/Crashpad", "Cursor Crash Reports", "Generated crash reports"),
            ("Library/Application Support/Windsurf/Cache", "Windsurf Cache", "Regenerable application cache"),
            ("Library/Application Support/Windsurf/Code Cache", "Windsurf Code Cache", "Regenerable code cache"),
            ("Library/Application Support/Windsurf/GPUCache", "Windsurf GPU Cache", "Regenerable GPU cache"),
            ("Library/Application Support/Windsurf/DawnWebGPUCache", "Windsurf WebGPU Cache", "Regenerable graphics cache"),
            ("Library/Application Support/Windsurf/DawnGraphiteCache", "Windsurf Graphics Cache", "Regenerable graphics cache"),
            ("Library/Application Support/Windsurf/CachedData", "Windsurf Cached Data", "Regenerable editor data"),
            ("Library/Application Support/Windsurf/CachedExtensionVSIXs", "Windsurf Extension Package Cache", "Downloaded VSIX extension installers"),
            ("Library/Application Support/Windsurf/logs", "Windsurf Logs", "Regenerable diagnostic logs"),
            ("Library/Application Support/Windsurf/Crashpad", "Windsurf Crash Reports", "Generated crash reports"),
            ("Library/Application Support/Code/Cache", "VS Code Cache", "Regenerable application cache"),
            ("Library/Application Support/Code/Code Cache", "VS Code Code Cache", "Regenerable code cache"),
            ("Library/Application Support/Code/GPUCache", "VS Code GPU Cache", "Regenerable GPU cache"),
            ("Library/Application Support/Code/DawnWebGPUCache", "VS Code WebGPU Cache", "Regenerable graphics cache"),
            ("Library/Application Support/Code/DawnGraphiteCache", "VS Code Graphics Cache", "Regenerable graphics cache"),
            ("Library/Application Support/Code/CachedData", "VS Code Cached Data", "Regenerable editor data"),
            ("Library/Application Support/Code/CachedExtensionVSIXs", "VS Code Extension Package Cache", "Downloaded VSIX extension installers"),
            ("Library/Application Support/Code/logs", "VS Code Logs", "Regenerable diagnostic logs"),
            ("Library/Application Support/Code/Crashpad", "VS Code Crash Reports", "Generated crash reports"),
            ("Library/Caches/dev.zed.Zed", "Zed Editor Cache", "Regenerable editor and language server cache"),
            ("Library/Logs/Zed", "Zed Editor Logs", "Regenerable diagnostic logs"),
            ("Library/Caches/JetBrains", "JetBrains IDE Caches", "Indexes and caches for IntelliJ, PyCharm, WebStorm, CLion, and Fleet"),
            ("Library/Logs/JetBrains", "JetBrains IDE Logs", "Diagnostic logs and thread dumps for JetBrains IDEs"),
            (".android/cache", "Android SDK Cache", "Cached Android SDK metadata and downloads"),
            (".android/build-cache", "Android Build Cache", "Cached Android build intermediates"),
            (".continue/index", "Continue IDE Code Index", "Local vector database and codebase index"),
            (".codex/cache", "Codex Cache", "Plugin catalog and app tool metadata, downloaded again when needed"),
            ("Library/Caches/com.openai.codex", "Codex App Cache", "Network cache and downloaded app updates"),
            ("Library/Application Support/Codex/GPUPersistentCache", "Codex GPU Cache", "Regenerable GPU cache"),
            ("Library/Application Support/Codex/GraphiteDawnCache", "Codex Graphics Cache", "Regenerable graphics cache"),
            ("Library/Application Support/Codex/component_crx_cache", "Codex Component Cache", "Downloaded browser components, fetched again when needed"),
            ("Library/Application Support/Codex/extensions_crx_cache", "Codex Extension Cache", "Downloaded extension packages, fetched again when needed"),
            ("Library/Application Support/Codex/download_cache", "Codex Download Cache", "Temporary downloads"),
            ("Library/Application Support/Codex/Crashpad", "Codex Crash Reports", "Generated crash reports"),
            ("Library/Caches/com.google.antigravity", "Antigravity App Cache", "Network cache and downloaded app updates"),
            ("Library/Caches/com.google.antigravity.ShipIt", "Antigravity Updater Cache", "Update installer files and logs"),
            ("Library/Application Support/Antigravity/Cache", "Antigravity Cache", "Regenerable application cache"),
            ("Library/Application Support/Antigravity/Code Cache", "Antigravity Code Cache", "Regenerable code cache"),
            ("Library/Application Support/Antigravity/GPUCache", "Antigravity GPU Cache", "Regenerable GPU cache"),
            ("Library/Application Support/Antigravity/DawnWebGPUCache", "Antigravity WebGPU Cache", "Regenerable graphics cache"),
            ("Library/Application Support/Antigravity/DawnGraphiteCache", "Antigravity Graphics Cache", "Regenerable graphics cache"),
            ("Library/Application Support/Antigravity/CachedData", "Antigravity Cached Data", "Regenerable editor data"),
            ("Library/Application Support/Antigravity/logs", "Antigravity Logs", "Regenerable diagnostic logs"),
            (".gemini/cache", "Gemini Agent Cache", "Downloaded models and execution cache")
        ]
        for location in aiCacheLocations {
            try Task.checkCancellation()
            await Task.yield()
            appendDirectory(
                homeDirectory.appendingPathComponent(location.path, isDirectory: true),
                category: .aiCaches,
                name: location.name,
                detail: location.detail,
                items: &items,
                issues: &issues
            )
        }

        appendOldClaudeBinaryVersions(items: &items, issues: &issues)

        // Session histories and workspace artifacts can contain screenshots,
        // documents, and tool outputs. They are removable only after review.
        appendClaudeProjects(items: &items, issues: &issues)
        let aiArtifactLocations: [(path: String, name: String, detail: String)] = [
            (".claude/file-history", "Claude Code File History", "Per-session file edit backups created by Claude Code"),
            (".codex/sessions", "Codex Active Sessions", "Active rollout histories and generated session artifacts"),
            (".codex/archived_sessions", "Codex Archived Sessions", "Archived rollout histories and generated session artifacts"),
            ("Library/Application Support/Cursor/User/workspaceStorage", "Cursor Workspace Storage", "Workspace indexes, chat history, and generated artifacts"),
            ("Library/Application Support/Codex/artifact-sessions", "Codex Artifact Sessions", "Documents and pages generated in Codex sessions"),
            (".gemini/antigravity/conversations", "Antigravity Conversations", "Agent conversation history"),
            (".gemini/antigravity/brain", "Antigravity Agent Memory", "Plans, notes, and artifacts kept by the agent")
        ]
        for location in aiArtifactLocations {
            try Task.checkCancellation()
            await Task.yield()
            appendDirectory(
                homeDirectory.appendingPathComponent(location.path, isDirectory: true),
                category: .aiGeneratedArtifacts,
                name: location.name,
                detail: location.detail,
                items: &items,
                issues: &issues
            )
        }

        appendAgentTemporaryBuilds(items: &items, issues: &issues)
        appendDirectory(
            xcodeRoot.appendingPathComponent("UserData/Previews", isDirectory: true),
            category: .aiGeneratedArtifacts,
            name: "Xcode Preview Environments",
            detail: "Preview environments can be recreated, but may contain simulator app data. Review before cleaning.",
            items: &items,
            issues: &issues
        )
        appendDirectory(
            xcodeRoot.appendingPathComponent("UserData/IB Support", isDirectory: true),
            category: .derivedData,
            name: "Xcode Interface Builder Cache",
            detail: "Interface Builder simulator rendering cache",
            items: &items,
            issues: &issues
        )
        appendProjectBuildFolders(items: &items)

        let simulatorResult = await simulatorInventory()
        items.append(contentsOf: simulatorResult.items)
        issues.append(contentsOf: simulatorResult.issues)

        appendCoreSimulatorRemainder(
            developerRoot.appendingPathComponent("CoreSimulator", isDirectory: true),
            currentItems: items,
            items: &items,
            issues: &issues
        )
        appendUnknownChildren(
            of: xcodeRoot,
            excludingNames: Set(["DerivedData", "Archives"] + deviceSupportFolderNames),
            items: &items,
            issues: &issues
        )
        appendUnknownChildren(
            of: developerRoot,
            excludingNames: ["Xcode", "CoreSimulator", "XCTestDevices"],
            items: &items,
            issues: &issues
        )

        // A symbolic link is never a cleanup candidate: it can point at a
        // location already listed (~/.swiftpm/cache links to
        // ~/Library/Caches/org.swift.swiftpm) or outside every known root.
        items = items.filter { item in item.url.map { !isSymbolicLink($0) } ?? true }
        items = items.map(estimatingClonedStorage)
        if let brew, let homebrewDryRun {
            await appendHomebrewCleanup(brew: brew, dryRun: homebrewDryRun, items: &items, issues: &issues)
        }
        if let brew, let homebrewAutoremoveDryRun {
            await appendHomebrewAutoremove(brew: brew, dryRun: homebrewAutoremoveDryRun, items: &items, issues: &issues)
        }
        let latestLocalSnapshotAt = await latestLocalSnapshot()

        return DeveloperStorageInventory(
            items: items.sorted { lhs, rhs in
                lhs.bytes == rhs.bytes
                    ? lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                    : lhs.bytes > rhs.bytes
            },
            accessIssues: issues,
            simulatorToolAvailable: simulatorResult.toolAvailable,
            latestLocalSnapshotAt: latestLocalSnapshotAt
        )
    }

    private func isSymbolicLink(_ url: URL) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    /// Read-only. A failure only means the explanation is not shown.
    private func latestLocalSnapshot() async -> Date? {
        (try? await commandRunner.run(
            executable: URL(fileURLWithPath: "/usr/bin/tmutil"),
            arguments: LocalSnapshotInventory.listArguments
        )).flatMap { LocalSnapshotInventory.parseSnapshotDates($0.standardOutput).last }
    }

    private func simulatorInventory() async -> (items: [DeveloperStorageItem], issues: [DeveloperStorageAccessIssue], toolAvailable: Bool) {
        do {
            let result = try await commandRunner.run(
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: ["simctl", "list", "--json"]
            )
            let inventory = try SimulatorInventoryParser().parse(result.standardOutput)
            let runtimeDiskImages: [SimulatorRuntimeDiskImageRecord]
            if let runtimeResult = try? await commandRunner.run(
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: ["simctl", "runtime", "list", "--json"]
            ) {
                runtimeDiskImages = (try? SimulatorInventoryParser().parseRuntimeDiskImages(runtimeResult.standardOutput)) ?? []
            } else {
                runtimeDiskImages = []
            }
            var items: [DeveloperStorageItem] = []
            let simulatorDeviceURLs = inventory.devices.compactMap { $0.dataPath.map { URL(fileURLWithPath: $0, isDirectory: true) } }
            let measuredBytes = allocatedBytesUsingDU(at: simulatorDeviceURLs)

            for device in inventory.devices {
                try? Task.checkCancellation()
                let isActive = device.state.localizedCaseInsensitiveCompare("Booted") == .orderedSame
                let decision = policy.decision(
                    for: .simulatorDevices,
                    isAvailable: device.isAvailable,
                    isActive: isActive
                )
                let url = device.dataPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
                items.append(makeItem(
                    id: "simulator-device:\(device.udid)",
                    category: .simulatorDevices,
                    // The same model usually exists once per installed runtime,
                    // so the runtime is part of the name, not just the detail.
                    name: "\(device.name) · \(runtimeDisplayName(device.runtimeIdentifier))",
                    detail: device.state,
                    url: url,
                    externalIdentifier: device.udid,
                    isAvailable: device.isAvailable,
                    decision: decision,
                    premeasuredBytes: url.flatMap { measuredBytes[$0.standardizedFileURL.path] }
                ))
            }

            for runtime in inventory.runtimes {
                try? Task.checkCancellation()
                let decision = policy.decision(for: .simulatorRuntimes, isAvailable: runtime.isAvailable)
                let diskImage = runtimeDiskImages.first { $0.runtimeIdentifier == runtime.identifier }
                let url = (diskImage?.runtimeBundlePath ?? runtime.bundlePath).map { URL(fileURLWithPath: $0, isDirectory: true) }
                let lastUsedDetail = diskImage?.lastUsedAt.map { " · Last used \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""
                items.append(makeItem(
                    id: "simulator-runtime:\(diskImage?.identifier ?? runtime.identifier)",
                    category: .simulatorRuntimes,
                    name: runtime.name,
                    detail: "Version \(runtime.version)\(lastUsedDetail)",
                    url: url,
                    externalIdentifier: diskImage?.identifier ?? runtime.identifier,
                    isAvailable: runtime.isAvailable,
                    decision: decision,
                    premeasuredBytes: diskImage?.sizeBytes ?? url.flatMap(runtimeVolumeUsedBytes)
                ))
            }
            return (items, [], true)
        } catch {
            return (
                [],
                [DeveloperStorageAccessIssue(path: "/usr/bin/xcrun simctl", message: error.localizedDescription)],
                false
            )
        }
    }

    /// Simulator devices and XCTest clones are APFS clones, and a local snapshot
    /// holds older blocks of any item, so allocated size can overstate what
    /// removal frees. Every preselected item is estimated, so the guaranteed
    /// total never relies on allocated size; review-only items are estimated
    /// only for the clone-heavy device categories to keep scans short.
    private func estimatingClonedStorage(_ item: DeveloperStorageItem) -> DeveloperStorageItem {
        let isDevice = item.category == .simulatorDevices || item.category == .xctestDevices
        guard item.recommendation == .recommended || (isDevice && item.recommendation == .review),
              item.bytes > 0,
              let url = item.url,
              !Task.isCancelled else {
            return item
        }
        return item.withMinimumReclaimableBytes(reclaimEstimator.minimumReclaimableBytes(at: url))
    }

    /// One item per project, so a running Xcode blocks only the projects it
    /// has open. Shared caches such as ModuleCache.noindex appear separately.
    private func appendDerivedDataProjects(
        of root: URL,
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) {
        guard fileManager.fileExists(atPath: root.path) else { return }
        do {
            let children = try fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
            for child in children {
                try Task.checkCancellation()
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                let name: String
                let detail: String
                if let workspacePath = derivedDataWorkspacePath(child) {
                    name = URL(fileURLWithPath: workspacePath).deletingPathExtension().lastPathComponent
                    detail = fileManager.fileExists(atPath: workspacePath)
                        ? "Build data for \(abbreviatingHome(workspacePath))"
                        : "Project no longer exists at \(abbreviatingHome(workspacePath))"
                } else if let projectName = derivedDataProjectName(child.lastPathComponent) {
                    // Some project folders, for example one holding only
                    // SourcePackages, have no info.plist to name the workspace.
                    name = projectName
                    detail = "Build data for \(projectName) · project location not recorded by Xcode"
                } else {
                    name = child.lastPathComponent
                    detail = "Shared Xcode build data"
                }
                items.append(makeItem(
                    id: "path:\(child.standardizedFileURL.path)",
                    category: .derivedData,
                    name: name,
                    detail: detail,
                    url: child,
                    externalIdentifier: nil,
                    isAvailable: true,
                    decision: policy.decision(for: .derivedData),
                    issues: &issues
                ))
            }
        } catch is CancellationError {
            return
        } catch {
            issues.append(DeveloperStorageAccessIssue(path: root.path, message: error.localizedDescription))
        }
    }

    /// Xcode names per-project folders "<Name>-<28 lowercase letters>".
    /// Shared caches such as ModuleCache.noindex do not match.
    private func derivedDataProjectName(_ folderName: String) -> String? {
        folderName.wholeMatch(of: /(.+)-[a-z]{28}/).map { String($0.1) }
    }

    private func derivedDataWorkspacePath(_ folder: URL) -> String? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("info.plist")),
              let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            return nil
        }
        return plist["WorkspacePath"] as? String
    }

    private func abbreviatingHome(_ path: String) -> String {
        let home = homeDirectory.standardizedFileURL.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// XCTest clones are registered in simctl's "testing" device set, which
    /// gives a supported removal path and live Booted state. Folders simctl
    /// does not list stay unclassified. If simctl is unavailable, the whole
    /// directory is reported for diagnosis only, as before.
    private func appendXCTestDevices(
        _ root: URL,
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) async {
        guard fileManager.fileExists(atPath: root.path) else { return }
        let devices: [SimulatorDeviceRecord]
        do {
            let result = try await commandRunner.run(
                executable: URL(fileURLWithPath: "/usr/bin/xcrun"),
                arguments: ["simctl", "--set", "testing", "list", "devices", "--json"]
            )
            devices = try SimulatorInventoryParser().parse(result.standardOutput).devices
        } catch {
            issues.append(DeveloperStorageAccessIssue(path: "/usr/bin/xcrun simctl --set testing", message: error.localizedDescription))
            items.append(makeItem(
                id: "path:\(root.standardizedFileURL.path)",
                category: .xctestDevices,
                name: "XCTest Devices",
                detail: "Test device environments and data",
                url: root,
                externalIdentifier: nil,
                isAvailable: true,
                decision: policy.unverifiedXCTestDecision(),
                issues: &issues
            ))
            return
        }

        let testSessionActive = devices.hasActiveTestSession
        let deviceURLs = devices.map { root.appendingPathComponent($0.udid, isDirectory: true) }
        let measuredBytes = allocatedBytesUsingDU(at: deviceURLs.filter { fileManager.fileExists(atPath: $0.path) })
        for (device, url) in zip(devices, deviceURLs) {
            if Task.isCancelled { return }
            await Task.yield()
            let exists = fileManager.fileExists(atPath: url.path)
            let isActive = device.state.localizedCaseInsensitiveCompare("Booted") == .orderedSame
            items.append(makeItem(
                id: "xctest-device:\(device.udid)",
                category: .xctestDevices,
                name: "\(device.name) · \(runtimeDisplayName(device.runtimeIdentifier))",
                detail: device.state + (exists ? "" : " · Folder already removed"),
                url: exists ? url : nil,
                externalIdentifier: device.udid,
                isAvailable: device.isAvailable,
                decision: testSessionActive && !isActive
                    ? policy.xctestSessionActiveDecision()
                    : policy.decision(for: .xctestDevices, isAvailable: device.isAvailable, isActive: isActive),
                premeasuredBytes: exists ? (measuredBytes[url.standardizedFileURL.path] ?? 0) : 0
            ))
        }

        let registered = Set(devices.map(\.udid))
        let children = (try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for child in children where !registered.contains(child.lastPathComponent) {
            if Task.isCancelled { return }
            await Task.yield()
            guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let item = makeItem(
                id: "path:\(child.standardizedFileURL.path)",
                category: .xctestDevices,
                name: child.lastPathComponent,
                detail: "XCTest data not registered with simctl",
                url: child,
                externalIdentifier: nil,
                isAvailable: true,
                decision: policy.unverifiedXCTestDecision(),
                issues: &issues
            )
            if item.bytes >= 1_000_000 {
                items.append(item)
            }
        }
    }

    /// Homebrew reports reclaimable space itself with a dry run. Its own
    /// cache folder is not listed here, so the space is not counted twice.
    private func appendHomebrewCleanup(
        brew: URL,
        dryRun: Task<DeveloperToolCommandResult, any Error>,
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) async {
        do {
            let result = try await dryRun.value
            guard let bytes = HomebrewCleanup.parseReclaimedBytes(result.standardOutput), bytes > 0 else { return }
            let decision = policy.homebrewCleanupDecision()
            items.append(DeveloperStorageItem(
                id: "homebrew-cleanup:\(brew.path)",
                category: .packageCaches,
                name: "Homebrew Old Versions & Downloads",
                detail: "Estimated by brew cleanup --dry-run",
                url: nil,
                bytes: bytes,
                activity: decision.activity,
                recoverability: decision.recoverability,
                cleanupMechanism: decision.mechanism,
                consequence: decision.consequence,
                recommendation: decision.recommendation,
                recommendationReason: decision.reason,
                externalIdentifier: brew.path,
                isAvailable: true
            ))
        } catch is CancellationError {
            return
        } catch {
            issues.append(DeveloperStorageAccessIssue(path: "\(brew.path) cleanup --dry-run", message: error.localizedDescription))
        }
    }

    /// Homebrew reports unused dependencies with `brew autoremove --dry-run`.
    /// Review-tier only, because a developer may still invoke an orphaned
    /// dependency directly from the shell.
    private func appendHomebrewAutoremove(
        brew: URL,
        dryRun: Task<DeveloperToolCommandResult, any Error>,
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) async {
        do {
            let result = try await dryRun.value
            let formulae = HomebrewCleanup.parseAutoremoveFormulae(result.standardOutput)
            guard !formulae.isEmpty else { return }
            let cellar = HomebrewCleanup.cellarDirectory(forExecutable: brew)
            var totalBytes: Int64 = 0
            for formula in formulae {
                try Task.checkCancellation()
                await Task.yield()
                let formulaDir = cellar.appendingPathComponent(formula, isDirectory: true)
                guard fileManager.fileExists(atPath: formulaDir.path), !isSymbolicLink(formulaDir) else { continue }
                totalBytes += measure(formulaDir, issues: &issues).bytes
            }
            let preview = formulae.prefix(5).joined(separator: ", ")
            let extra = formulae.count > 5 ? " +\(formulae.count - 5) more" : ""
            let noun = formulae.count == 1 ? "dependency" : "dependencies"
            let decision = policy.homebrewAutoremoveDecision()
            items.append(DeveloperStorageItem(
                id: "homebrew-autoremove:\(brew.path)",
                category: .packageCaches,
                name: "Homebrew Unused Dependencies",
                detail: "\(formulae.count) unused \(noun): \(preview)\(extra)",
                url: nil,
                bytes: totalBytes,
                activity: decision.activity,
                recoverability: decision.recoverability,
                cleanupMechanism: decision.mechanism,
                consequence: decision.consequence,
                recommendation: decision.recommendation,
                recommendationReason: decision.reason,
                externalIdentifier: brew.path,
                isAvailable: true
            ))
        } catch is CancellationError {
            return
        } catch {
            issues.append(DeveloperStorageAccessIssue(path: "\(brew.path) autoremove --dry-run", message: error.localizedDescription))
        }
    }

    /// Claude Code's auto-updater leaves superseded binary versions under
    /// `~/.local/share/claude/versions/`. Fail-closed: older binaries are
    /// offered only when `~/.local/bin/claude` is a symlink resolving directly
    /// to an existing active binary inside that versions directory.
    private func appendOldClaudeBinaryVersions(
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) {
        let linkURL = homeDirectory.appendingPathComponent(".local/bin/claude")
        let versionsDir = homeDirectory.appendingPathComponent(".local/share/claude/versions", isDirectory: true)
        guard fileManager.fileExists(atPath: versionsDir.path),
              !isSymbolicLink(versionsDir),
              isSymbolicLink(linkURL) else { return }

        let activeURL = linkURL.resolvingSymlinksInPath().standardizedFileURL
        let resolvedVersionsDir = versionsDir.resolvingSymlinksInPath().standardizedFileURL
        guard activeURL.deletingLastPathComponent().path == resolvedVersionsDir.path,
              fileManager.fileExists(atPath: activeURL.path) else { return }

        let activeVersion = activeURL.lastPathComponent
        guard let children = try? fileManager.contentsOfDirectory(
            at: versionsDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let decision = policy.oldClaudeVersionDecision(activeVersion: activeVersion)
        for child in children {
            if isSymbolicLink(child) { continue }
            let resolvedChild = child.resolvingSymlinksInPath().standardizedFileURL
            if resolvedChild.path == activeURL.path { continue }
            guard let values = try? child.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            let bytes = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            guard bytes > 0 else { continue }
            items.append(makeItem(
                id: "path:\(child.standardizedFileURL.path)",
                category: .aiCaches,
                name: "Claude Code Old Version (\(child.lastPathComponent))",
                detail: "Superseded by active version \(activeVersion)",
                url: child,
                externalIdentifier: nil,
                isAvailable: true,
                decision: decision,
                premeasuredBytes: bytes,
                issues: &issues
            ))
        }
    }

    /// Lists each Claude Code project folder under `~/.claude/projects/`
    /// individually so the user can review and clean old or orphaned projects
    /// without removing active ones. Falls back to the parent folder when only
    /// loose files exist directly inside `~/.claude/projects/`.
    private func appendClaudeProjects(
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) {
        let projectsDir = homeDirectory.appendingPathComponent(".claude/projects", isDirectory: true)
        guard fileManager.fileExists(atPath: projectsDir.path), !isSymbolicLink(projectsDir) else { return }
        let projectFolders = subdirectories(of: projectsDir)
        guard !projectFolders.isEmpty else {
            appendDirectory(
                projectsDir,
                category: .aiGeneratedArtifacts,
                name: "Claude Code Project Sessions",
                detail: "Transcripts, tool results, screenshots, and generated session artifacts",
                items: &items,
                issues: &issues
            )
            return
        }
        let decision = policy.decision(for: .aiGeneratedArtifacts)
        for project in projectFolders {
            let lastActivity = latestModification(in: project)
            let lastUsed = lastActivity.map { " · last used \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
            let originalPath = claudeProjectOriginalPath(in: project)
            let isOrphaned = originalPath.map { !fileManager.fileExists(atPath: $0) } ?? false
            let displayName: String = if let originalPath {
                URL(fileURLWithPath: originalPath).lastPathComponent
            } else {
                claudeProjectName(project.lastPathComponent)
            }
            let detail: String = if let originalPath, isOrphaned {
                "Orphaned project (folder no longer exists: \(originalPath))\(lastUsed)"
            } else if let originalPath {
                "Workspace: \(originalPath)\(lastUsed)"
            } else {
                "Transcripts, tool results, and session artifacts\(lastUsed)"
            }
            let item = makeItem(
                id: "path:\(project.standardizedFileURL.path)",
                category: .aiGeneratedArtifacts,
                name: isOrphaned ? "Claude Orphaned Project · \(displayName)" : "Claude Project · \(displayName)",
                detail: detail,
                url: project,
                externalIdentifier: nil,
                isAvailable: true,
                decision: decision,
                issues: &issues
            )
            if item.bytes > 0 {
                items.append(item)
            }
        }
    }

    /// Recovers the real workspace path for a `~/.claude/projects/<encoded>` directory
    /// from `sessions-index.json` (`originalPath`) or the first `.jsonl` transcript (`cwd`).
    private func claudeProjectOriginalPath(in projectDirectory: URL) -> String? {
        let indexURL = projectDirectory.appendingPathComponent("sessions-index.json")
        if let data = try? Data(contentsOf: indexURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let direct = json["originalPath"] as? String, direct.hasPrefix("/") {
                return direct
            }
            if let entries = json["entries"] as? [[String: Any]] {
                for entry in entries {
                    if let path = entry["projectPath"] as? String, path.hasPrefix("/") {
                        return path
                    }
                }
            }
        }

        guard let children = try? fileManager.contentsOfDirectory(
            at: projectDirectory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        for file in children where file.pathExtension.lowercased() == "jsonl" {
            guard let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            guard let chunk = try? handle.read(upToCount: 8192) else { continue }
            for line in String(decoding: chunk, as: UTF8.self).split(separator: "\n") {
                guard let lineData = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                      let cwd = obj["cwd"] as? String,
                      cwd.hasPrefix("/") else { continue }
                return cwd
            }
        }
        return nil
    }

    /// A closed Claude session's temporary folder (screenshots, videos,
    /// builds, scratch files) is one recommended item. Live sessions, folders
    /// not named after a session, and every folder when the session registry
    /// cannot be read keep the narrower Xcode-build-only scan.
    private func appendAgentTemporaryBuilds(items: inout [DeveloperStorageItem], issues: inout [DeveloperStorageAccessIssue]) {
        guard fileManager.fileExists(atPath: agentTemporaryRoot.path) else { return }
        let liveSessions = sessionRegistry.liveSessionIDs()
        var sessionFolders: [URL] = []
        if let liveSessions {
            for project in subdirectories(of: agentTemporaryRoot) {
                for session in subdirectories(of: project) {
                    guard UUID(uuidString: session.lastPathComponent) != nil,
                          !liveSessions.contains(session.lastPathComponent.lowercased()) else { continue }
                    appendClosedSession(session, project: project, items: &items, issues: &issues)
                    sessionFolders.append(session.standardizedFileURL)
                }
            }
        }
        appendAgentTemporaryBuilds(excluding: sessionFolders, items: &items, issues: &issues)
    }

    private func subdirectories(of url: URL) -> [URL] {
        ((try? fileManager.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )) ?? []).filter { child in
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true && values?.isSymbolicLink != true
        }
    }

    private func appendClosedSession(
        _ session: URL,
        project: URL,
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) {
        let lastActivity = latestModification(in: session)
        let isRecent = lastActivity.map { now().timeIntervalSince($0) < 3_600 } ?? true
        let decision = isRecent ? policy.recentClaudeSessionDecision() : policy.closedClaudeSessionDecision()
        let lastUsed = lastActivity.map { " · last used \($0.formatted(date: .abbreviated, time: .shortened))" } ?? ""
        let item = makeItem(
            id: "path:\(session.standardizedFileURL.path)",
            category: .aiGeneratedArtifacts,
            name: "Claude session · \(claudeProjectName(project.lastPathComponent))",
            detail: "Closed session \(session.lastPathComponent.prefix(8))\(lastUsed)",
            url: session,
            externalIdentifier: ClaudeSessionRegistry.itemIdentifierPrefix + session.lastPathComponent.lowercased(),
            isAvailable: true,
            decision: decision,
            issues: &issues
        )
        // Most short sessions leave almost nothing behind; listing dozens of
        // empty rows would bury the large ones.
        if item.bytes >= 1_000_000 {
            items.append(item)
        }
    }

    /// Newest modification among the folder and two levels below it: enough to
    /// notice recent writes to images, scratchpad, or tasks without a full walk.
    private func latestModification(in folder: URL) -> Date? {
        var dates: [Date] = []
        func record(_ url: URL) {
            if let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                dates.append(date)
            }
        }
        record(folder)
        for child in (try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            record(child)
            for grandchild in (try? fileManager.contentsOfDirectory(at: child, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                record(grandchild)
            }
        }
        return dates.max()
    }

    /// "-Users-name-PetroCheck" becomes "PetroCheck"; spare sessions read
    /// "spare session". Folder names flatten paths, so this is a label only.
    private func claudeProjectName(_ folderName: String) -> String {
        let homePrefix = homeDirectory.standardizedFileURL.path.replacingOccurrences(of: "/", with: "-") + "-"
        var name = folderName.hasPrefix(homePrefix) ? String(folderName.dropFirst(homePrefix.count)) : folderName
        if name.hasPrefix("-claude-spares-") { return "spare session" }
        if let worktree = name.range(of: "--claude-worktrees-") {
            name = String(name[..<worktree.lowerBound]) + " worktree"
        }
        return name.isEmpty ? "home folder" : name
    }

    private func appendAgentTemporaryBuilds(
        excluding sessionFolders: [URL],
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) {
        var accessErrors: [DeveloperStorageAccessIssue] = []
        guard let enumerator = fileManager.enumerator(
            at: agentTemporaryRoot,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles],
            errorHandler: { url, error in
                accessErrors.append(DeveloperStorageAccessIssue(path: url.path, message: error.localizedDescription))
                return true
            }
        ) else {
            issues.append(DeveloperStorageAccessIssue(path: agentTemporaryRoot.path, message: "Unable to read agent temporary data; size is unknown."))
            return
        }
        for case let url as URL in enumerator {
            if Task.isCancelled { break }
            let depth = enumerator.level
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true || depth > 4 || sessionFolders.contains(url.standardizedFileURL) {
                enumerator.skipDescendants(); continue
            }
            guard values?.isDirectory == true else { continue }
            let plistURL = url.appendingPathComponent("info.plist")
            let build = url.appendingPathComponent("Build", isDirectory: true)
            guard fileManager.fileExists(atPath: build.path),
                  let data = try? Data(contentsOf: plistURL),
                  let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  plist["WorkspacePath"] is String else { continue }
            // Recognition requires an Xcode workspace marker, not a folder name.
            // Agent sessions, worktrees, and scripts are not cache candidates.
            enumerator.skipDescendants()
            let decision = DeveloperStorageDecision(
                activity: .unknown, recoverability: .recreatable, mechanism: .trash,
                consequence: .temporarySlowdown, recommendation: .review,
                reason: "Xcode build output created in a Claude temporary session. Stop the owning task before moving it to Trash; the next build recreates it."
            )
            items.append(makeItem(
                id: "path:\(url.standardizedFileURL.path)", category: .aiGeneratedArtifacts,
                name: "Claude build data: \(url.lastPathComponent)",
                detail: "Recognized Xcode DerivedData inside an agent temporary session",
                url: url, externalIdentifier: nil, isAvailable: true,
                decision: decision, issues: &issues
            ))
        }
        issues.append(contentsOf: accessErrors)
    }

    private static let defaultProjectRootNames = [
        "Developer",
        "Projects",
        "Code",
        "Workspace",
        "Repos",
        "GitHub"
    ]

    private func appendProjectBuildFolders(items: inout [DeveloperStorageItem]) {
        let roots: [URL]
        if let projectRoots {
            roots = projectRoots
        } else {
            roots = Self.defaultProjectRootNames.map { homeDirectory.appendingPathComponent($0, isDirectory: true) }
        }
        let existingPaths = Set(items.compactMap { $0.url?.standardizedFileURL.path })
        let candidates = (try? ProjectBuildScanner().scan(
            roots: roots,
            minimumSize: 1_000_000,
            fileManager: fileManager
        )) ?? []
        for candidate in candidates {
            let canonicalPath = candidate.url.standardizedFileURL.path
            guard !existingPaths.contains(canonicalPath) else { continue }
            let decision = policy.decision(forProjectBuild: candidate.classification)
            let item = DeveloperStorageItem(
                id: "path:\(canonicalPath)",
                category: .projectBuildFolders,
                name: candidate.displayName,
                detail: "\(candidate.classification.ecosystem) · \(abbreviatingHome(candidate.projectURL.path))",
                url: candidate.url,
                bytes: candidate.sizeBytes,
                createdAt: nil,
                modifiedAt: candidate.lastModified,
                activity: decision.activity,
                recoverability: decision.recoverability,
                cleanupMechanism: decision.mechanism,
                consequence: decision.consequence,
                recommendation: decision.recommendation,
                recommendationReason: decision.reason,
                isAvailable: true
            )
            items.append(item)
        }
    }

    private func appendDirectory(
        _ url: URL,
        category: DeveloperStorageCategory,
        name: String,
        detail: String,
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) {
        guard fileManager.fileExists(atPath: url.path) else { return }
        let decision = policy.decision(for: category)
        items.append(makeItem(
            id: "path:\(url.standardizedFileURL.path)",
            category: category,
            name: name,
            detail: detail,
            url: url,
            externalIdentifier: nil,
            isAvailable: true,
            decision: decision,
            issues: &issues
        ))
    }

    private func appendChildren(
        of root: URL,
        category: DeveloperStorageCategory,
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) {
        guard fileManager.fileExists(atPath: root.path) else { return }
        do {
            for child in try fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) {
                try Task.checkCancellation()
                guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                let decision = policy.decision(for: category)
                items.append(makeItem(
                    id: "path:\(child.standardizedFileURL.path)",
                    category: category,
                    name: child.lastPathComponent,
                    detail: root.lastPathComponent,
                    url: child,
                    externalIdentifier: nil,
                    isAvailable: true,
                    decision: decision,
                    issues: &issues
                ))
            }
        } catch {
            issues.append(DeveloperStorageAccessIssue(path: root.path, message: error.localizedDescription))
        }
    }

    private func appendArchiveChildren(
        of root: URL,
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) {
        guard fileManager.fileExists(atPath: root.path) else { return }
        do {
            let dateFolders = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])
            for dateFolder in dateFolders {
                let archives = (try? fileManager.contentsOfDirectory(at: dateFolder, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey])) ?? []
                for archive in archives where archive.pathExtension.lowercased() == "xcarchive" {
                    try Task.checkCancellation()
                    let decision = policy.decision(for: .archives)
                    items.append(makeItem(
                        id: "path:\(archive.standardizedFileURL.path)",
                        category: .archives,
                        name: archive.deletingPathExtension().lastPathComponent,
                        detail: "Xcode archive · \(dateFolder.lastPathComponent)",
                        url: archive,
                        externalIdentifier: nil,
                        isAvailable: true,
                        decision: decision,
                        issues: &issues
                    ))
                }
            }
        } catch {
            issues.append(DeveloperStorageAccessIssue(path: root.path, message: error.localizedDescription))
        }
    }

    private func appendAndroidAVDChildren(
        of root: URL,
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) {
        guard fileManager.fileExists(atPath: root.path) else { return }
        do {
            let children = try fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )
            for child in children where child.pathExtension.lowercased() == "avd" {
                try Task.checkCancellation()
                let decision = policy.decision(for: .androidEmulators)
                items.append(makeItem(
                    id: "path:\(child.standardizedFileURL.path)",
                    category: .androidEmulators,
                    name: child.deletingPathExtension().lastPathComponent,
                    detail: "Android Virtual Device (AVD)",
                    url: child,
                    externalIdentifier: nil,
                    isAvailable: true,
                    decision: decision,
                    issues: &issues
                ))
            }
        } catch {
            issues.append(DeveloperStorageAccessIssue(path: root.path, message: error.localizedDescription))
        }
    }

    private func appendCoreSimulatorRemainder(
        _ root: URL,
        currentItems: [DeveloperStorageItem],
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) {
        guard fileManager.fileExists(atPath: root.path) else { return }
        let rootSize = allocatedBytesUsingDU(at: root) ?? 0
        let deviceBytes = currentItems
            .filter { $0.category == .simulatorDevices }
            .filter { item in item.url?.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") == true }
            .reduce(Int64(0)) { $0 + $1.bytes }
        let remainder = max(0, rootSize - deviceBytes)
        guard remainder >= 1_000_000 else { return }
        let decision = policy.decision(for: .otherDeveloperData)
        items.append(DeveloperStorageItem(
            id: "core-simulator-remainder",
            category: .otherDeveloperData,
            name: "CoreSimulator Support Data",
            detail: "Logs, caches, images, and metadata not owned by an individual device",
            url: root,
            bytes: remainder,
            activity: decision.activity,
            recoverability: decision.recoverability,
            cleanupMechanism: decision.mechanism,
            consequence: decision.consequence,
            recommendation: decision.recommendation,
            recommendationReason: decision.reason,
            isAvailable: true
        ))
    }

    private func appendUnknownChildren(
        of root: URL,
        excludingNames: Set<String>,
        items: inout [DeveloperStorageItem],
        issues: inout [DeveloperStorageAccessIssue]
    ) {
        guard fileManager.fileExists(atPath: root.path) else { return }
        do {
            let children = try fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
            for child in children where !excludingNames.contains(child.lastPathComponent) {
                try Task.checkCancellation()
                let decision = policy.decision(for: .otherDeveloperData)
                if child.lastPathComponent == "CoreDevice" {
                    items.append(DeveloperStorageItem(
                        id: "path:\(child.standardizedFileURL.path)",
                        category: .otherDeveloperData,
                        name: "CoreDevice Mounted Filesystems",
                        detail: "Mounted device filesystems are protected and excluded from recursive size scans",
                        url: child,
                        bytes: 0,
                        activity: .active,
                        recoverability: .unknown,
                        cleanupMechanism: .unsupported,
                        consequence: .dataLossRisk,
                        recommendation: .protected,
                        recommendationReason: "This location exposes mounted device filesystems and must not be traversed or cleaned as ordinary files.",
                        isAvailable: true
                    ))
                    continue
                }
                let item = makeItem(
                    id: "path:\(child.standardizedFileURL.path)",
                    category: .otherDeveloperData,
                    name: child.lastPathComponent,
                    detail: "Additional developer storage",
                    url: child,
                    externalIdentifier: nil,
                    isAvailable: true,
                    decision: decision,
                    issues: &issues
                )
                if item.bytes >= 1_000_000 {
                    items.append(item)
                }
            }
        } catch {
            issues.append(DeveloperStorageAccessIssue(path: root.path, message: error.localizedDescription))
        }
    }

    private func makeItem(
        id: String,
        category: DeveloperStorageCategory,
        name: String,
        detail: String,
        url: URL?,
        externalIdentifier: String?,
        isAvailable: Bool,
        decision: DeveloperStorageDecision,
        premeasuredBytes: Int64? = nil,
        issues: inout [DeveloperStorageAccessIssue]
    ) -> DeveloperStorageItem {
        let measurement: (bytes: Int64, createdAt: Date?, modifiedAt: Date?)
        if let premeasuredBytes {
            let dates = url.flatMap { try? $0.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey]) }
            measurement = (premeasuredBytes, dates?.creationDate, dates?.contentModificationDate)
        } else {
            measurement = measure(url, issues: &issues)
        }
        return DeveloperStorageItem(
            id: id,
            category: category,
            name: name,
            detail: detail,
            url: url,
            bytes: measurement.bytes,
            createdAt: measurement.createdAt,
            modifiedAt: measurement.modifiedAt,
            activity: decision.activity,
            recoverability: decision.recoverability,
            cleanupMechanism: decision.mechanism,
            consequence: decision.consequence,
            recommendation: decision.recommendation,
            recommendationReason: decision.reason,
            externalIdentifier: externalIdentifier,
            isAvailable: isAvailable
        )
    }

    private func makeItem(
        id: String,
        category: DeveloperStorageCategory,
        name: String,
        detail: String,
        url: URL?,
        externalIdentifier: String?,
        isAvailable: Bool,
        decision: DeveloperStorageDecision,
        premeasuredBytes: Int64? = nil
    ) -> DeveloperStorageItem {
        var ignoredIssues: [DeveloperStorageAccessIssue] = []
        return makeItem(
            id: id,
            category: category,
            name: name,
            detail: detail,
            url: url,
            externalIdentifier: externalIdentifier,
            isAvailable: isAvailable,
            decision: decision,
            premeasuredBytes: premeasuredBytes,
            issues: &ignoredIssues
        )
    }

    private func measure(_ url: URL?, issues: inout [DeveloperStorageAccessIssue]) -> (bytes: Int64, createdAt: Date?, modifiedAt: Date?) {
        guard let url else { return (0, nil, nil) }
        let dates = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        guard fileManager.fileExists(atPath: url.path) else {
            return (0, dates?.creationDate, dates?.contentModificationDate)
        }
        if let bytes = allocatedBytesUsingDU(at: url) {
            return (bytes, dates?.creationDate, dates?.contentModificationDate)
        }
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
            options: []
        ) else {
            issues.append(DeveloperStorageAccessIssue(path: url.path, message: "Unable to enumerate directory"))
            return (0, dates?.creationDate, dates?.contentModificationDate)
        }

        var bytes: Int64 = 0
        for case let fileURL as URL in enumerator {
            if Task.isCancelled { break }
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            bytes += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return (bytes, dates?.creationDate, dates?.contentModificationDate)
    }

    /// `du` uses the same allocated-block accounting users see in storage tools
    /// and is substantially faster than materializing every URL in Swift for
    /// multi-gigabyte Simulator device trees. It is invoked directly, never
    /// through a shell, and falls back to FileManager traversal on failure.
    private func allocatedBytesUsingDU(at url: URL) -> Int64? {
        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        process.arguments = ["-sk", url.path]
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let firstField = String(decoding: data, as: UTF8.self).split(whereSeparator: { $0 == "\t" || $0 == " " }).first,
                  let kibibytes = Int64(firstField) else {
                return nil
            }
            return kibibytes * 1_024
        } catch {
            return nil
        }
    }

    private func allocatedBytesUsingDU(at urls: [URL]) -> [String: Int64] {
        let uniqueURLs = Dictionary(grouping: urls, by: { $0.standardizedFileURL.path }).compactMap(\.value.first)
        guard !uniqueURLs.isEmpty else { return [:] }

        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        process.arguments = ["-sk"] + uniqueURLs.map(\.path)
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return [:] }

            var sizes: [String: Int64] = [:]
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                let fields = line.split(separator: "\t", maxSplits: 1)
                guard fields.count == 2, let kibibytes = Int64(fields[0]) else { continue }
                sizes[URL(fileURLWithPath: String(fields[1])).standardizedFileURL.path] = kibibytes * 1_024
            }
            return sizes
        } catch {
            return [:]
        }
    }

    /// Simulator runtimes are mounted disk images. Walking their bundle path
    /// traverses the entire mounted OS and can take minutes. Volume capacity
    /// metadata gives an immediate used-size estimate without touching every
    /// file in the runtime.
    private func runtimeVolumeUsedBytes(at url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.volumeURLKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let volumeURL = values.volume,
              volumeURL.standardizedFileURL.path != "/",
              let total = values.volumeTotalCapacity,
              let available = values.volumeAvailableCapacity else {
            return nil
        }
        return max(0, Int64(total - available))
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-27-2" becomes "iOS 27.2".
    static func runtimeDisplayName(_ identifier: String) -> String {
        let parts = identifier
            .replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: "")
            .split(separator: "-")
        guard let platform = parts.first, parts.count > 1 else { return parts.joined(separator: " ") }
        return "\(platform) \(parts.dropFirst().joined(separator: "."))"
    }

    private func runtimeDisplayName(_ identifier: String) -> String {
        Self.runtimeDisplayName(identifier)
    }
}
