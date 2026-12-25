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

@MainActor
@Observable
final class StorageMapController {
    var activeRootURL: URL?
    var navigationStack: [URL] = []
    var liveFolders: [FolderUsage] = []
    var isMeasuringLive = false
    var liveMessage: String?
    var deepCleanTarget: StorageLocation?

    let quickRoots: [StorageMapQuickRoot]

    @ObservationIgnored private var liveTask: Task<Void, Never>?

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates: [(String, URL)] = [
            ("Home (~)", home),
            ("~/Library", home.appendingPathComponent("Library", isDirectory: true)),
            ("Downloads", home.appendingPathComponent("Downloads", isDirectory: true)),
            ("Documents", home.appendingPathComponent("Documents", isDirectory: true))
        ]
        self.quickRoots = candidates.enumerated().compactMap { index, candidate in
            guard FileManager.default.fileExists(atPath: candidate.1.path) else { return nil }
            return StorageMapQuickRoot(id: index, label: candidate.0, url: candidate.1)
        }
    }

    var currentDirectoryURL: URL? {
        navigationStack.last ?? activeRootURL
    }

    func selectScanResults() {
        liveTask?.cancel()
        isMeasuringLive = false
        activeRootURL = nil
        navigationStack = []
        liveMessage = nil
    }

    func cancelLiveMeasurement() {
        liveTask?.cancel()
        isMeasuringLive = false
    }

    func chooseCustomFolder() {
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

    func drillInto(_ url: URL, store: ScanReviewStore) {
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

    func navigateUp() {
        guard navigationStack.count > 1 else { return }
        navigationStack.removeLast()
        if let parent = navigationStack.last {
            measureDirectory(parent, root: activeRootURL ?? parent)
        }
    }

    func jumpToBreadcrumb(index: Int) {
        guard index < navigationStack.count else { return }
        navigationStack = Array(navigationStack.prefix(index + 1))
        if let target = navigationStack.last {
            measureDirectory(target, root: activeRootURL ?? target)
        }
    }

    func mapDirectory(_ url: URL, asNewRoot: Bool) {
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

    func openInDeepCleaning(_ url: URL) {
        var isDir: ObjCBool = false
        let targetURL: URL
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            targetURL = url
        } else {
            targetURL = url.deletingLastPathComponent()
        }
        deepCleanTarget = StorageLocation(name: targetURL.lastPathComponent, path: targetURL.path, explanation: "")
    }

    /// Starting, cancelling or leaving a measurement sets the state itself, so a
    /// cancelled task must not write anything: another one may be running.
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
                        liveMessage = "Stopped measuring remaining small folders after 30s."
                        break
                    }
                    if entry.issue != nil { continue }
                    let done = try? await explorer.measure(entry)
                    try Task.checkCancellation()
                    if let done, let bytes = done.bytes, bytes > 0 {
                        measured.append(FolderUsage(
                            url: URL(fileURLWithPath: done.path),
                            name: done.name,
                            bytes: bytes,
                            fileCount: 0
                        ))
                        liveFolders = Array(measured.sorted { $0.bytes > $1.bytes }.prefix(30))
                    }
                }
                isMeasuringLive = false
            } catch {
                guard !Task.isCancelled else { return }
                liveMessage = error.localizedDescription
                isMeasuringLive = false
            }
        }
    }
}

struct StorageMapView: View {
    let store: ScanReviewStore
    @State private var controller = StorageMapController()

    private var displayedFolders: [FolderUsage] {
        if controller.activeRootURL != nil {
            return controller.liveFolders
        }
        return store.folderUsage
    }

    private var totalBytes: Int64 {
        displayedFolders.reduce(Int64(0)) { $0 + $1.bytes }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                StorageMapHeaderSection(controller: controller)
                StorageMapRootSelectorBar(
                    hasScanResults: !store.folderUsage.isEmpty,
                    controller: controller
                )

                if let liveMessage = controller.liveMessage {
                    Text(liveMessage)
                        .font(.caption)
                        .foregroundStyle(Color.cleanerWarning)
                }

                if store.isScanning && controller.activeRootURL == nil {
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
                } else if controller.isMeasuringLive && displayedFolders.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView("Measuring folder sizes in \(controller.currentDirectoryURL?.lastPathComponent ?? "folder")…")
                        Button("Cancel") {
                            controller.cancelLiveMeasurement()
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
                            controller.mapDirectory(FileManager.default.homeDirectoryForCurrentUser, asNewRoot: true)
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Scan Approved Folders") {
                            controller.selectScanResults()
                            store.startOrCancelScan()
                        }
                        .buttonStyle(.bordered)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .cleanerSurface()
                } else {
                    HStack {
                        Text("\(counted(displayedFolders.count, "item"))")
                            .font(.subheadline.weight(.medium))
                        if controller.isMeasuringLive {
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

                    TreemapSwiftUILayout {
                        ForEach(Array(displayedFolders.enumerated()), id: \.element.rowID) { index, folder in
                            TreemapTile(
                                name: folder.name,
                                url: folder.url,
                                bytes: folder.bytes,
                                rank: index,
                                count: displayedFolders.count,
                                store: store,
                                controller: controller
                            )
                            .layoutValue(key: TreemapWeightKey.self, value: Double(max(folder.bytes, 1)))
                        }
                    }
                    .frame(height: 420)
                    .cleanerSurface()

                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(controller.currentDirectoryURL == nil ? "Largest Scanned Folders" : "Largest Items in \(controller.currentDirectoryURL?.lastPathComponent ?? "")")
                                .font(.headline)
                            Spacer()
                            if let current = controller.currentDirectoryURL {
                                Button("Open in Deep Cleaning…", systemImage: "magnifyingglass.circle") {
                                    controller.openInDeepCleaning(current)
                                }
                                .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)

                        Divider()

                        let rows = Array(displayedFolders.prefix(20))
                        ForEach(rows, id: \.rowID) { folder in
                            StorageFolderRow(
                                name: folder.name,
                                url: folder.url,
                                bytes: folder.bytes,
                                fileCount: folder.fileCount,
                                totalBytes: totalBytes,
                                store: store,
                                controller: controller
                            )
                            if folder.id != rows.last?.id {
                                Divider().padding(.leading, 44)
                            }
                        }
                    }
                    .cleanerSurface()
                }
            }
            .padding(24)
        }
        .sheet(item: $controller.deepCleanTarget) { location in
            StorageFolderBrowser(root: location, startInDeepCleaning: true)
        }
        .onAppear {
            // Auto-map Home (~) right away if no scan has populated folderUsage yet so Storage Map
            // works immediately without forcing the user to add folders manually.
            if store.folderUsage.isEmpty && !store.isScanning && controller.activeRootURL == nil && controller.liveFolders.isEmpty {
                controller.mapDirectory(FileManager.default.homeDirectoryForCurrentUser, asNewRoot: true)
            }
        }
        .onDisappear {
            controller.cancelLiveMeasurement()
        }
    }
}

private struct TreemapWeightKey: LayoutValueKey {
    static let defaultValue: Double = 1
}

private struct TreemapSwiftUILayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let weights = subviews.map { $0[TreemapWeightKey.self] }
        let localBounds = CGRect(origin: .zero, size: bounds.size)
        let rects = TreemapLayout.rects(forWeights: weights, in: localBounds)
        for (subview, rect) in zip(subviews, rects) {
            let width = max(0, rect.width - 2)
            let height = max(0, rect.height - 2)
            subview.place(
                at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: width, height: height)
            )
        }
    }
}

struct StorageMapQuickRoot: Identifiable {
    let id: Int
    let label: String
    let url: URL
}

private struct StorageMapBreadcrumb: Identifiable {
    let id: Int
    let title: String
    let isLast: Bool
}

private struct StorageMapHeaderSection: View {
    let controller: StorageMapController

    private var breadcrumbs: [StorageMapBreadcrumb] {
        let stack = controller.navigationStack
        let lastIndex = stack.count - 1
        return stack.enumerated().map { index, url in
            StorageMapBreadcrumb(
                id: index,
                title: url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent,
                isLast: index == lastIndex
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CleanerPageHeader("Storage Map") {
                if controller.navigationStack.count > 1 {
                    Button {
                        controller.navigateUp()
                    } label: {
                        Label("Up", systemImage: "chevron.left")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if !controller.navigationStack.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(breadcrumbs) { crumb in
                            StorageMapBreadcrumbItem(crumb: crumb, controller: controller)
                        }
                    }
                }
            }
        }
    }
}

private struct StorageMapBreadcrumbItem: View {
    let crumb: StorageMapBreadcrumb
    let controller: StorageMapController

    var body: some View {
        if crumb.id > 0 {
            Text("/").foregroundStyle(.tertiary)
        }
        Button(crumb.title) {
            controller.jumpToBreadcrumb(index: crumb.id)
        }
        .buttonStyle(.plain)
        .font(crumb.isLast ? .subheadline.weight(.semibold) : .subheadline)
        .foregroundStyle(crumb.isLast ? Color.primary : Color.accentColor)
    }
}

private struct StorageMapRootSelectorBar: View {
    let hasScanResults: Bool
    let controller: StorageMapController

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if hasScanResults {
                    Button("Scan Results") {
                        controller.selectScanResults()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(controller.activeRootURL == nil ? Color.accentColor : nil)
                }

                ForEach(controller.quickRoots) { item in
                    StorageMapQuickRootButton(
                        label: item.label,
                        url: item.url,
                        isActive: controller.activeRootURL?.standardizedFileURL == item.url.standardizedFileURL,
                        controller: controller
                    )
                }

                Button("Choose Folder…", systemImage: "folder") {
                    controller.chooseCustomFolder()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}

private struct StorageMapQuickRootButton: View {
    let label: String
    let url: URL
    let isActive: Bool
    let controller: StorageMapController

    var body: some View {
        Button(label) {
            controller.mapDirectory(url, asNewRoot: true)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(isActive ? Color.accentColor : nil)
    }
}

private struct TreemapTile: View {
    let name: String
    let url: URL
    let bytes: Int64
    let rank: Int
    let count: Int
    let store: ScanReviewStore
    let controller: StorageMapController

    @State private var isHovered = false
    @State private var fitsText = false

    var body: some View {
        Button {
            controller.drillInto(url, store: store)
        } label: {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(tileColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isHovered ? Color.white.opacity(0.6) : Color.clear, lineWidth: 2)
                )
                .onGeometryChange(for: Bool.self) { proxy in
                    proxy.size.width > 55 && proxy.size.height > 32
                } action: { fits in
                    fitsText = fits
                }
                .overlay(alignment: .topLeading) {
                    if fitsText {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(ByteCountFormatter.cleanerString(from: bytes))
                                .font(.caption2)
                                .opacity(0.9)
                        }
                        .padding(6)
                        .foregroundStyle(.white)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("\(name) — \(ByteCountFormatter.cleanerString(from: bytes))")
        .contextMenu {
            Button { controller.drillInto(url, store: store) } label: {
                Label("Open Folder", systemImage: "folder")
            }
            Button { controller.openInDeepCleaning(url) } label: {
                Label("Open in Deep Cleaning…", systemImage: "magnifyingglass.circle")
            }
            Button { store.revealInFinder(forURL: url) } label: {
                Label("Reveal in Finder", systemImage: "magnifyingglass")
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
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
    let name: String
    let url: URL
    let bytes: Int64
    let fileCount: Int
    let totalBytes: Int64
    let store: ScanReviewStore
    let controller: StorageMapController

    private var share: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(bytes) / Double(totalBytes)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "folder.fill")
                .foregroundStyle(Color.accentColor)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(url.path(percentEncoded: false))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .layoutPriority(1)

            Spacer()

            HStack(spacing: 12) {
                if fileCount > 0 {
                    Text("\(counted(fileCount, "file"))")
                }
                Text(share.formatted(.percent.precision(.fractionLength(0...1))))
                    .monospacedDigit()
                Text(ByteCountFormatter.cleanerString(from: bytes))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            .font(.caption)
            .foregroundStyle(Color.cleanerSecondaryText)
            .fixedSize()

            Button("Open") { controller.drillInto(url, store: store) }
                .controlSize(.small)

            Button {
                store.revealInFinder(forURL: url)
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Reveal in Finder")
            .accessibilityLabel("Reveal \(name) in Finder")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .contextMenu {
            Button("Open Folder") { controller.drillInto(url, store: store) }
            Button("Open in Deep Cleaning…") { controller.openInDeepCleaning(url) }
            Button("Reveal in Finder") { store.revealInFinder(forURL: url) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
        }
    }
}
