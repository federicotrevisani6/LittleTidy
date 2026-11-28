import AppKit
import LittleTidyCore
import SwiftUI

/// Row-based squarified treemap layout. Pure geometry so it can be unit-tested
/// independently of SwiftUI rendering.
enum TreemapLayout {
    /// Returns one rect per weight, in input order, tiling `bounds` with area
    /// proportional to each weight. Weights are expected sorted largest-first.
    static func rects(forWeights weights: [Double], in bounds: CGRect) -> [CGRect] {
        let count = weights.count
        guard count > 0, bounds.width > 0, bounds.height > 0 else {
            return Array(repeating: .zero, count: count)
        }
        let total = weights.reduce(0, +)
        guard total > 0 else {
            return Array(repeating: .zero, count: count)
        }

        let totalArea = Double(bounds.width) * Double(bounds.height)
        let areas = weights.map { $0 / total * totalArea }

        var result = Array(repeating: CGRect.zero, count: count)
        var free = bounds
        var start = 0

        while start < count {
            let side = Double(min(free.width, free.height))

            // Grow the current row while the worst aspect ratio keeps improving.
            var end = start + 1
            var rowAreas = [areas[start]]
            var worst = worstAspect(rowAreas, side: side)
            while end < count {
                let candidate = rowAreas + [areas[end]]
                let candidateWorst = worstAspect(candidate, side: side)
                if candidateWorst > worst {
                    break
                }
                rowAreas = candidate
                worst = candidateWorst
                end += 1
            }

            let rowArea = rowAreas.reduce(0, +)
            let thickness = CGFloat(rowArea / side)

            if free.width >= free.height {
                var y = free.minY
                for index in start..<end {
                    let height = CGFloat(areas[index] / rowArea) * free.height
                    result[index] = CGRect(x: free.minX, y: y, width: thickness, height: height)
                    y += height
                }
                free = CGRect(x: free.minX + thickness, y: free.minY, width: free.width - thickness, height: free.height)
            } else {
                var x = free.minX
                for index in start..<end {
                    let width = CGFloat(areas[index] / rowArea) * free.width
                    result[index] = CGRect(x: x, y: free.minY, width: width, height: thickness)
                    x += width
                }
                free = CGRect(x: free.minX, y: free.minY + thickness, width: free.width, height: free.height - thickness)
            }
            start = end
        }
        return result
    }

    private static func worstAspect(_ areas: [Double], side: Double) -> Double {
        let sum = areas.reduce(0, +)
        guard sum > 0, side > 0 else {
            return .infinity
        }
        let thickness = sum / side
        var worst = 0.0
        for area in areas {
            let length = area / thickness
            guard length > 0 else {
                return .infinity
            }
            worst = max(worst, max(thickness / length, length / thickness))
        }
        return worst
    }
}

struct StorageMapView: View {
    @ObservedObject var store: ScanReviewStore
    @State private var activeRootURL: URL?
    @State private var navigationStack: [URL] = []
    @State private var liveFolders: [FolderUsage] = []
    @State private var isMeasuringLive = false
    @State private var liveMessage: String?
    @State private var liveTask: Task<Void, Never>?
    @State private var deepCleanTarget: StorageLocation?

    private var currentDirectoryURL: URL? {
        navigationStack.last ?? activeRootURL
    }

    private var displayedFolders: [FolderUsage] {
        if activeRootURL != nil {
            return liveFolders
        }
        return store.folderUsage
    }

    private var totalBytes: Int64 {
        displayedFolders.reduce(Int64(0)) { $0 + $1.bytes }
    }

    private var quickRoots: [StorageMapQuickRoot] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [(String, URL)] = [
            ("Home (~)", home),
            ("~/Library", home.appendingPathComponent("Library", isDirectory: true)),
            ("Downloads", home.appendingPathComponent("Downloads", isDirectory: true)),
            ("Documents", home.appendingPathComponent("Documents", isDirectory: true))
        ]
        return candidates.enumerated().compactMap { index, candidate in
            guard FileManager.default.fileExists(atPath: candidate.1.path) else { return nil }
            return StorageMapQuickRoot(id: index, label: candidate.0, url: candidate.1)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                StorageMapHeaderSection(
                    navigationStack: navigationStack,
                    onNavigateUp: { navigateUp() }
                )
                .environment(
                    \.storageMapJumpToBreadcrumb,
                    StorageMapBreadcrumbAction(ownerID: ObjectIdentifier(store)) { jumpToBreadcrumb(index: $0) }
                )
                StorageMapRootSelectorBar(
                    hasScanResults: !store.folderUsage.isEmpty,
                    activeRootURL: activeRootURL,
                    quickRoots: quickRoots,
                    onSelectScanResults: {
                        liveTask?.cancel()
                        isMeasuringLive = false
                        activeRootURL = nil
                        navigationStack = []
                        liveMessage = nil
                    },
                    onChooseCustomFolder: { chooseCustomFolder() }
                )
                .environment(
                    \.storageMapSelectRoot,
                    StorageMapSelectRootAction(ownerID: ObjectIdentifier(store)) { mapDirectory($0, asNewRoot: true) }
                )

                if let liveMessage {
                    Text(liveMessage)
                        .font(.caption)
                        .foregroundStyle(Color.cleanerWarning)
                }

                if store.isScanning && activeRootURL == nil {
                    VStack(spacing: 12) {
                        ProgressView("Scanning folders for Storage Map…")
                        if let loc = store.currentScanLocation {
                            Text(loc)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Text("\(store.scannedFiles.formatted()) files indexed so far")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(32)
                    .cleanerSurface()
                } else if isMeasuringLive && displayedFolders.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView("Measuring folder sizes in \(currentDirectoryURL?.lastPathComponent ?? "folder")…")
                        Button("Cancel") {
                            liveTask?.cancel()
                            isMeasuringLive = false
                        }
                        .controlSize(.small)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(32)
                    .cleanerSurface()
                } else if displayedFolders.isEmpty {
                    ContentUnavailableView {
                        Label("No Storage Data Yet", systemImage: "chart.pie")
                    } description: {
                        Text("Inspect your Home directory right away or run a full scan across your approved folders (\(store.scanRoots.map(\.lastPathComponent).joined(separator: ", "))).")
                    } actions: {
                        Button("Map Home (~)") {
                            mapDirectory(FileManager.default.homeDirectoryForCurrentUser, asNewRoot: true)
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Scan Approved Folders") {
                            activeRootURL = nil
                            navigationStack = []
                            store.startOrCancelScan()
                        }
                        .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .cleanerSurface()
                } else {
                    HStack {
                        Text("\(displayedFolders.count) items")
                            .font(.subheadline.weight(.medium))
                        if isMeasuringLive {
                            ProgressView()
                                .controlSize(.small)
                            Text("Updating…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(ByteCountFormatter.cleanerString(from: totalBytes)) mapped")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    GeometryReader { geometry in
                        let bounds = CGRect(origin: .zero, size: geometry.size)
                        let weights = displayedFolders.map { Double(max($0.bytes, 1)) }
                        let rects = TreemapLayout.rects(forWeights: weights, in: bounds)

                        ZStack(alignment: .topLeading) {
                            ForEach(Array(displayedFolders.enumerated()), id: \.element.rowID) { index, folder in
                                TreemapTile(
                                    folder: folder,
                                    rank: index,
                                    count: displayedFolders.count,
                                    onSelect: {
                                        drillInto(folder.url)
                                    },
                                    onReveal: {
                                        store.revealInFinder(forURL: folder.url)
                                    },
                                    onDeepClean: {
                                        openInDeepCleaning(folder.url)
                                    }
                                )
                                .frame(width: max(0, rects[index].width - 2), height: max(0, rects[index].height - 2))
                                .offset(x: rects[index].minX, y: rects[index].minY)
                            }
                        }
                    }
                    .frame(height: 420)
                    .cleanerSurface()

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(currentDirectoryURL == nil ? "Largest Scanned Folders" : "Largest Items in \(currentDirectoryURL?.lastPathComponent ?? "")")
                                .font(.headline)
                            Spacer()
                            if let current = currentDirectoryURL {
                                Button("Open in Deep Cleaning…", systemImage: "magnifyingglass.circle") {
                                    openInDeepCleaning(current)
                                }
                                .controlSize(.small)
                            }
                        }

                        ForEach(displayedFolders.prefix(20), id: \.rowID) { folder in
                            StorageFolderRow(
                                folder: folder,
                                totalBytes: totalBytes,
                                onDrillDown: { drillInto(folder.url) },
                                onDeepClean: { openInDeepCleaning(folder.url) },
                                reveal: { store.revealInFinder(forURL: folder.url) }
                            )
                        }
                    }
                    .padding(16)
                    .cleanerSurface()
                }
            }
            .padding(24)
        }
        .sheet(item: $deepCleanTarget) { location in
            StorageFolderBrowser(root: location, startInDeepCleaning: true)
        }
        .onAppear {
            // Auto-map Home (~) right away if no scan has populated folderUsage yet so Storage Map
            // works immediately without forcing the user to add folders manually.
            if store.folderUsage.isEmpty && !store.isScanning && activeRootURL == nil && liveFolders.isEmpty {
                mapDirectory(FileManager.default.homeDirectoryForCurrentUser, asNewRoot: true)
            }
        }
        .onDisappear {
            liveTask?.cancel()
        }
    }

    private func chooseCustomFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "Map Folder"
        if panel.runModal() == .OK, let url = panel.url {
            mapDirectory(url, asNewRoot: true)
        }
    }

    private func drillInto(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            store.revealInFinder(forURL: url)
            return
        }
        // Don't drill into packages like .app / .photoslibrary; reveal them instead.
        let pkgExts: Set<String> = ["app", "framework", "bundle", "photoslibrary", "xcodeproj", "xcworkspace"]
        if pkgExts.contains(url.pathExtension.lowercased()) {
            store.revealInFinder(forURL: url)
            return
        }

        if activeRootURL == nil {
            mapDirectory(url, asNewRoot: true)
        } else {
            mapDirectory(url, asNewRoot: false)
        }
    }

    private func navigateUp() {
        guard navigationStack.count > 1 else { return }
        navigationStack.removeLast()
        if let parent = navigationStack.last {
            measureDirectory(parent, root: activeRootURL ?? parent)
        }
    }

    private func jumpToBreadcrumb(index: Int) {
        guard index < navigationStack.count else { return }
        navigationStack = Array(navigationStack.prefix(index + 1))
        if let target = navigationStack.last {
            measureDirectory(target, root: activeRootURL ?? target)
        }
    }

    private func mapDirectory(_ url: URL, asNewRoot: Bool) {
        let standardized = url.standardizedFileURL
        if asNewRoot {
            activeRootURL = standardized
            navigationStack = [standardized]
        } else {
            if navigationStack.last?.standardizedFileURL != standardized {
                navigationStack.append(standardized)
            }
        }
        measureDirectory(standardized, root: activeRootURL ?? standardized)
    }

    private func measureDirectory(_ directory: URL, root: URL) {
        liveTask?.cancel()
        liveFolders = []
        liveMessage = nil
        isMeasuringLive = true

        liveTask = Task {
            let explorer = FolderExplorer(allowedRoots: [root])
            do {
                let listing = try await explorer.list(at: directory)
                try Task.checkCancellation()
                var measured: [FolderUsage] = []
                let deadline = Date().addingTimeInterval(30)

                for entry in listing.entries {
                    try Task.checkCancellation()
                    if Date() > deadline {
                        await MainActor.run {
                            liveMessage = "Stopped measuring remaining small folders after 30s."
                        }
                        break
                    }
                    if entry.issue != nil { continue }
                    if let done = try? await explorer.measure(entry), let bytes = done.bytes, bytes > 0 {
                        measured.append(FolderUsage(
                            url: URL(fileURLWithPath: done.path),
                            name: done.name,
                            bytes: bytes,
                            fileCount: 0
                        ))
                        let snapshot = Array(measured.sorted { $0.bytes > $1.bytes }.prefix(30))
                        await MainActor.run {
                            liveFolders = snapshot
                        }
                    }
                }
                await MainActor.run {
                    isMeasuringLive = false
                }
            } catch is CancellationError {
                await MainActor.run { isMeasuringLive = false }
            } catch {
                await MainActor.run {
                    liveMessage = error.localizedDescription
                    isMeasuringLive = false
                }
            }
        }
    }

    private func openInDeepCleaning(_ url: URL) {
        var isDir: ObjCBool = false
        let targetURL: URL
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            targetURL = url
        } else {
            targetURL = url.deletingLastPathComponent()
        }
        deepCleanTarget = StorageLocation(name: targetURL.lastPathComponent, path: targetURL.path, explanation: "")
    }
}

private struct StorageMapQuickRoot: Identifiable {
    let id: Int
    let label: String
    let url: URL
}

private struct StorageMapBreadcrumb: Identifiable {
    let id: Int
    let title: String
    let isLast: Bool
}

private struct StorageMapBreadcrumbAction: Equatable {
    let ownerID: ObjectIdentifier?
    let perform: (Int) -> Void

    init(ownerID: ObjectIdentifier? = nil, perform: @escaping (Int) -> Void = { _ in }) {
        self.ownerID = ownerID
        self.perform = perform
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.ownerID == rhs.ownerID }
    func callAsFunction(_ index: Int) { perform(index) }
}

private struct StorageMapSelectRootAction: Equatable {
    let ownerID: ObjectIdentifier?
    let perform: (URL) -> Void

    init(ownerID: ObjectIdentifier? = nil, perform: @escaping (URL) -> Void = { _ in }) {
        self.ownerID = ownerID
        self.perform = perform
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.ownerID == rhs.ownerID }
    func callAsFunction(_ url: URL) { perform(url) }
}

private extension EnvironmentValues {
    @Entry var storageMapJumpToBreadcrumb = StorageMapBreadcrumbAction()
    @Entry var storageMapSelectRoot = StorageMapSelectRootAction()
}

private struct StorageMapHeaderSection: View {
    let navigationStack: [URL]
    let onNavigateUp: () -> Void

    private var breadcrumbs: [StorageMapBreadcrumb] {
        let lastIndex = navigationStack.count - 1
        return navigationStack.enumerated().map { index, url in
            StorageMapBreadcrumb(
                id: index,
                title: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent,
                isLast: index == lastIndex
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Storage Map")
                    .font(.title2.weight(.semibold))
                Spacer()
                if navigationStack.count > 1 {
                    Button(action: onNavigateUp) {
                        Label("Up", systemImage: "chevron.left")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if !navigationStack.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(breadcrumbs) { crumb in
                            StorageMapBreadcrumbItem(crumb: crumb)
                        }
                    }
                }
            } else {
                Text("Interactive treemap of your largest folders. Click any tile to drill into subfolders, or right-click to open in Deep Cleaning.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct StorageMapBreadcrumbItem: View {
    let crumb: StorageMapBreadcrumb
    @Environment(\.storageMapJumpToBreadcrumb) private var jumpToBreadcrumb

    var body: some View {
        if crumb.id > 0 {
            Text("/").foregroundStyle(.tertiary)
        }
        Button(crumb.title) {
            jumpToBreadcrumb(crumb.id)
        }
        .buttonStyle(.plain)
        .font(crumb.isLast ? .subheadline.weight(.semibold) : .subheadline)
        .foregroundStyle(crumb.isLast ? Color.primary : Color.accentColor)
    }
}

private struct StorageMapRootSelectorBar: View {
    let hasScanResults: Bool
    let activeRootURL: URL?
    let quickRoots: [StorageMapQuickRoot]
    let onSelectScanResults: () -> Void
    let onChooseCustomFolder: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if hasScanResults {
                    Button("Scan Results", action: onSelectScanResults)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(activeRootURL == nil ? Color.accentColor : nil)
                }

                ForEach(quickRoots) { item in
                    StorageMapQuickRootButton(
                        item: item,
                        isActive: activeRootURL?.standardizedFileURL == item.url.standardizedFileURL
                    )
                }

                Button("Choose Folder…", systemImage: "folder", action: onChooseCustomFolder)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }
}

private struct StorageMapQuickRootButton: View {
    let item: StorageMapQuickRoot
    let isActive: Bool
    @Environment(\.storageMapSelectRoot) private var selectRoot

    var body: some View {
        Button(item.label) {
            selectRoot(item.url)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(isActive ? Color.accentColor : nil)
    }
}

private struct TreemapTile: View {
    let folder: FolderUsage
    let rank: Int
    let count: Int
    let onSelect: () -> Void
    let onReveal: () -> Void
    let onDeepClean: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(tileColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(isHovered ? Color.white.opacity(0.6) : Color.clear, lineWidth: 2)
                    )

                GeometryReader { proxy in
                    if proxy.size.width > 55, proxy.size.height > 32 {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.name)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(ByteCountFormatter.cleanerString(from: folder.bytes))
                                .font(.caption2)
                                .opacity(0.9)
                        }
                        .padding(6)
                        .foregroundStyle(.white)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("\(folder.name) — \(ByteCountFormatter.cleanerString(from: folder.bytes))")
        .contextMenu {
            Button { onSelect() } label: {
                Label("Open Folder", systemImage: "folder")
            }
            Button { onDeepClean() } label: {
                Label("Open in Deep Cleaning…", systemImage: "magnifyingglass.circle")
            }
            Button { onReveal() } label: {
                Label("Reveal in Finder", systemImage: "magnifyingglass")
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(folder.url.path, forType: .string)
            } label: {
                Label("Copy Path", systemImage: "doc.on.clipboard")
            }
        }
    }

    private var tileColor: Color {
        let progress = count > 1 ? Double(rank) / Double(count - 1) : 0
        return Color(hue: 0.58, saturation: 0.85 - progress * 0.5, brightness: 0.55 + progress * 0.2)
    }
}

private struct StorageFolderRow: View {
    let folder: FolderUsage
    let totalBytes: Int64
    let onDrillDown: () -> Void
    let onDeepClean: () -> Void
    let reveal: () -> Void

    private var share: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(folder.bytes) / Double(totalBytes)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "folder.fill")
                .foregroundStyle(Color.accentColor)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(folder.url.path(percentEncoded: false))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .layoutPriority(1)

            Spacer()

            HStack(spacing: 12) {
                if folder.fileCount > 0 {
                    Text("\(folder.fileCount) files")
                }
                Text(share.formatted(.percent.precision(.fractionLength(0...1))))
                Text(ByteCountFormatter.cleanerString(from: folder.bytes))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Button("Open", action: onDrillDown)
                .controlSize(.small)

            Button {
                reveal()
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Reveal in Finder")
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Open Folder", action: onDrillDown)
            Button("Open in Deep Cleaning…", action: onDeepClean)
            Button("Reveal in Finder", action: reveal)
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(folder.url.path, forType: .string)
            }
        }
    }
}
