import LittleTidyCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @State private var store = ScanReviewStore()
    @State private var systemCare = SystemCareStore()
    @Bindable private var physicalCleaning = PhysicalCleaningController.shared
    @State private var showingDeepCleaning = false
    @State private var isDropTargeted = false

    var body: some View {
        NavigationSplitView {
            SidebarView(store: store)
        } detail: {
            Group {
                if store.selectedSection.supportsItemSearch {
                    DetailView(store: store, systemCare: systemCare)
                        .modifier(ReviewSearchModifier(search: store.reviewSearch))
                } else {
                    DetailView(store: store, systemCare: systemCare)
                }
            }
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Menu {
                            Button {
                                store.chooseFolders()
                            } label: {
                                Label("Add Folders…", systemImage: "folder.badge.plus")
                            }
                            .keyboardShortcut("o", modifiers: [.command])

                            Button {
                                store.chooseAppFolders()
                            } label: {
                                Label("Add Application Folders…", systemImage: "app.badge")
                            }

                            Divider()

                            Button("Restore Default Locations") {
                                store.resetScanSettings()
                            }
                        } label: {
                            Label("Locations", systemImage: "folder")
                        }
                        .disabled(store.isScanning)

                        // Smart Care has its own Clean buttons; this older shortcut would be an unlabeled icon there.
                        if !store.selectedItems.isEmpty && store.selectedSection != .cleanupPlan && store.selectedSection != .smartCare {
                            Button {
                                store.selectedSection = .cleanupPlan
                            } label: {
                                Label(
                                    "Review & Clean (\(ByteCountFormatter.cleanerString(from: store.selectedBytes)))",
                                    systemImage: "arrow.right.circle.fill"
                                )
                            }
                            .buttonStyle(.borderedProminent)
                        }

                        if store.selectedSection != .smartCare {
                        Button {
                            if store.selectedSection.isSystemCare { systemCare.scan() }
                            else { store.startOrCancelScan() }
                        } label: {
                            Label(
                                isActiveScan ? "Cancel Scan" : "Scan",
                                systemImage: isActiveScan ? "xmark.circle" : "arrow.triangle.2.circlepath"
                            )
                        }
                        .keyboardShortcut("r", modifiers: [.command])
                        }
                    }
                }
        }
        .navigationSplitViewStyle(.balanced)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.accentColor, lineWidth: 3)
                    .background(Color.accentColor.opacity(0.08))
                    .overlay(
                        VStack(spacing: 12) {
                            Image(systemName: "arrow.down.doc.fill")
                                .font(.system(size: 48))
                                .foregroundStyle(Color.accentColor)
                                .accessibilityHidden(true)
                            Text("Drop folder to scan or application to inspect leftovers")
                                .font(.headline)
                        }
                    )
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .sheet(item: $store.pendingUninstallEvent) { event in
            AppLeftoverPromptView(event: event, store: store)
        }
        .sheet(isPresented: $physicalCleaning.showSetupSheet) {
            PhysicalCleaningSetupSheet(controller: physicalCleaning)
        }
        .sheet(isPresented: $showingDeepCleaning) {
            StorageFolderBrowser(root: StorageFolderBrowser.defaultDeepCleaningRoot, startInDeepCleaning: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .openDeepCleaningExplorer)) { _ in
            showingDeepCleaning = true
        }
    }

    private var isActiveScan: Bool { store.selectedSection.isSystemCare ? systemCare.isScanning : store.isScanning }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        Task { @MainActor in
            var droppedURLs: [URL] = []
            for provider in providers {
                if Task.isCancelled { return }
                if let url = await withCheckedContinuation({ (continuation: CheckedContinuation<URL?, Never>) in
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        continuation.resume(returning: url)
                    }
                }) {
                    droppedURLs.append(url)
                }
            }
            if !droppedURLs.isEmpty {
                store.handleDroppedURLs(droppedURLs)
            }
        }
        return true
    }
}

private struct ReviewSearchModifier: ViewModifier {
    @Bindable var search: ReviewSearchState

    func body(content: Content) -> some View {
        content.searchable(text: $search.text, prompt: "Filter items…")
    }
}
