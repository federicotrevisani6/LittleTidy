import AppKit
import LittleTidyCore
import Observation
import SwiftUI

@MainActor
@Observable
final class HomebrewPackagesStore {
    enum FilterTab: String, CaseIterable, Identifiable {
        case versioned = "Side-by-Side Versions"
        case standalone = "Standalone"
        case pinned = "Pinned"
        case all = "All Formulae"

        var id: String { rawValue }
    }

    var inventory: HomebrewPackageInventory = .empty
    var selectedTab: FilterTab = .versioned
    var isLoading = false
    var isUninstallingFormula: String?
    var errorMessage: String?
    var statusMessage: String?
    var pendingUninstall: HomebrewFormulaInfo?
    var isShowingUninstallConfirmation = false

    @ObservationIgnored private let inspector = HomebrewPackageInspector()

    func requestUninstall(_ formula: HomebrewFormulaInfo) {
        pendingUninstall = formula
        isShowingUninstallConfirmation = true
    }

    func clearPendingUninstall() {
        pendingUninstall = nil
        isShowingUninstallConfirmation = false
    }

    func filteredFamilies(matching searchText: String) -> [HomebrewVersionedFamily] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return inventory.versionedFamilies }
        return inventory.versionedFamilies.filter { family in
            family.family.localizedCaseInsensitiveContains(query)
                || family.formulae.contains { $0.name.localizedCaseInsensitiveContains(query) }
        }
    }

    func filteredFormulae(matching searchText: String) -> [HomebrewFormulaInfo] {
        let base: [HomebrewFormulaInfo] = switch selectedTab {
        case .versioned: inventory.versionedFamilies.flatMap(\.formulae)
        case .standalone: inventory.standaloneFormulae
        case .pinned: inventory.pinnedFormulae
        case .all: inventory.formulae
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return base }
        return base.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            inventory = try await inspector.inspect()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func uninstall(_ formula: HomebrewFormulaInfo) async -> Bool {
        guard let brew = inventory.brewExecutable, isUninstallingFormula == nil else { return false }
        isUninstallingFormula = formula.name
        errorMessage = nil
        statusMessage = nil
        defer { isUninstallingFormula = nil }

        let result = await inspector.uninstall(formula: formula, brewExecutable: brew)
        if result.succeeded {
            let freed = result.reclaimedBytes > 0
                ? " (\(ByteCountFormatter.cleanerString(from: result.reclaimedBytes)) freed)"
                : ""
            statusMessage = "\(result.message)\(freed)"
            await load()
            return true
        } else {
            errorMessage = result.message
            return false
        }
    }
}

@MainActor
@Observable
final class HomebrewSearchState {
    var text = ""
}

struct HomebrewPackagesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model = HomebrewPackagesStore()
    @State private var search = HomebrewSearchState()
    let store: ScanReviewStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Homebrew Packages")
                        .font(.title2.weight(.semibold))
                    Text("Spot side-by-side versions (such as python@3.11 and 3.12), pinned packages, and standalone installs. Removal runs brew uninstall without --force.")
                        .font(.caption)
                        .foregroundStyle(Color.cleanerSecondaryText)
                }
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await model.load() }
                }
                .disabled(model.isLoading || model.isUninstallingFormula != nil)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 12) {
                Picker("View", selection: $model.selectedTab) {
                    Text("Side-by-Side (\(model.inventory.versionedFamilies.count))").tag(HomebrewPackagesStore.FilterTab.versioned)
                    Text("Standalone (\(model.inventory.standaloneFormulae.count))").tag(HomebrewPackagesStore.FilterTab.standalone)
                    Text("Pinned (\(model.inventory.pinnedFormulae.count))").tag(HomebrewPackagesStore.FilterTab.pinned)
                    Text("All (\(model.inventory.formulae.count))").tag(HomebrewPackagesStore.FilterTab.all)
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                HomebrewSearchField(search: search)
            }

            if model.inventory.totalCellarBytes > 0 {
                Text("Total Cellar size across \(model.inventory.formulae.count) formulae: \(ByteCountFormatter.cleanerString(from: model.inventory.totalCellarBytes))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let status = model.statusMessage {
                Label(status, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(Color.cleanerSuccessText)
                    .padding(10)
                    .cleanerSurface()
            }

            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(Color.cleanerDangerText)
                    .padding(10)
                    .cleanerSurface()
            }

            if model.isLoading && model.inventory.formulae.isEmpty {
                ProgressView("Inspecting installed Homebrew formulae…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.inventory.brewExecutable == nil && !model.isLoading {
                ContentUnavailableView(
                    "Homebrew not found",
                    systemImage: "shippingbox",
                    description: Text("No standard Homebrew installation was found at /opt/homebrew/bin/brew or /usr/local/bin/brew.")
                )
            } else {
                HomebrewFormulaListSection(model: model, search: search)
            }
        }
        .padding(24)
        .frame(width: 820, height: 600)
        .task { await model.load() }
        .confirmationDialog(
            "Uninstall \(model.pendingUninstall?.name ?? "formula") via Homebrew?",
            isPresented: $model.isShowingUninstallConfirmation,
            titleVisibility: .visible,
            presenting: model.pendingUninstall
        ) { target in
            Button("Run brew uninstall", role: .destructive) {
                model.clearPendingUninstall()
                Task {
                    let changed = await model.uninstall(target)
                    if changed { store.refreshDeveloperStorage() }
                }
            }
            Button("Cancel", role: .cancel) { model.clearPendingUninstall() }
        } message: { target in
            Text("Runs `brew uninstall \(target.name)` (never uses --force). Frees roughly \(ByteCountFormatter.cleanerString(from: target.bytes)). You can reinstall it anytime with Homebrew.")
        }
    }
}

private struct HomebrewSearchField: View {
    @Bindable var search: HomebrewSearchState

    var body: some View {
        TextField("Filter formulae…", text: $search.text)
            .textFieldStyle(.roundedBorder)
            .frame(width: 170)
    }
}

private struct HomebrewFormulaListSection: View {
    let model: HomebrewPackagesStore
    let search: HomebrewSearchState

    var body: some View {
        if model.selectedTab == .versioned {
            HomebrewVersionedFamiliesList(model: model, search: search)
        } else {
            HomebrewFlatFormulaeList(model: model, search: search)
        }
    }
}

private struct HomebrewVersionedFamiliesList: View {
    let model: HomebrewPackagesStore
    let search: HomebrewSearchState

    var body: some View {
        let families = model.filteredFamilies(matching: search.text)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(families, id: \.rowID) { family in
                    HomebrewVersionedFamilyCard(
                        familyName: family.family,
                        totalBytes: family.totalBytes,
                        formulae: family.formulae,
                        model: model
                    )
                }
            }
        }
        .overlay {
            ContentUnavailableView(
                "No side-by-side versions found",
                systemImage: "checkmark.circle",
                description: Text("You do not have multiple versioned formulae (like python@3.11 and python@3.12) installed side by side.")
            )
            .opacity(families.isEmpty ? 1 : 0)
            .allowsHitTesting(families.isEmpty)
            .accessibilityHidden(!families.isEmpty)
        }
    }
}

private struct HomebrewFlatFormulaeList: View {
    let model: HomebrewPackagesStore
    let search: HomebrewSearchState

    var body: some View {
        let formulae = model.filteredFormulae(matching: search.text)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(formulae, id: \.rowID) { formula in
                    HomebrewFormulaRow(
                        formula: formula,
                        model: model
                    )
                    .padding(12)
                    .cleanerSurface()
                }
            }
        }
        .overlay {
            ContentUnavailableView(
                "No matching formulae",
                systemImage: "shippingbox",
                description: Text("Try another tab or clear the search filter.")
            )
            .opacity(formulae.isEmpty ? 1 : 0)
            .allowsHitTesting(formulae.isEmpty)
            .accessibilityHidden(!formulae.isEmpty)
        }
    }
}

private struct HomebrewVersionedFamilyCard: View {
    let familyName: String
    let totalBytes: Int64
    let formulae: [HomebrewFormulaInfo]
    let model: HomebrewPackagesStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(familyName) (\(formulae.count) installed)")
                    .font(.headline)
                Spacer()
                Text(ByteCountFormatter.cleanerString(from: totalBytes))
                    .font(.callout.bold().monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ForEach(formulae, id: \.rowID) { formula in
                HomebrewFormulaRow(formula: formula, model: model)
            }
        }
        .padding(12)
        .cleanerSurface()
    }
}

private struct HomebrewFormulaRow: View {
    let formula: HomebrewFormulaInfo
    let model: HomebrewPackagesStore

    private var isUninstalling: Bool {
        model.isUninstallingFormula == formula.name
    }

    private var isBusy: Bool {
        model.isUninstallingFormula != nil
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(formula.name)
                        .font(.callout.weight(.semibold))
                        .textSelection(.enabled)
                    if let versionText = formula.installedVersions.first {
                        Text(formula.installedVersions.count > 1 ? "\(versionText) (+\(formula.installedVersions.count - 1) older)" : versionText)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if formula.isPinned {
                        SmartCareChip(text: "Pinned", tint: Color.cleanerWarningText, fill: Color.cleanerWarning)
                    }
                    if formula.isStandalone {
                        SmartCareChip(text: "No dependents", tint: Color.cleanerSuccessText, fill: Color.cleanerSuccess)
                    }
                }

                if !formula.requiredBy.isEmpty {
                    let list = formula.requiredBy.prefix(5).joined(separator: ", ")
                    let suffix = formula.requiredBy.count > 5 ? " (+\(formula.requiredBy.count - 5) more)" : ""
                    Text("Required by: \(list)\(suffix)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if formula.isPinned {
                    Text("Pinned formulae are skipped by brew cleanup. Unpin with brew unpin \(formula.name) before uninstalling.")
                        .font(.caption)
                        .foregroundStyle(Color.cleanerWarningText)
                } else {
                    Text(formula.installedOnRequest ? "Installed directly by you. Nothing else in Homebrew depends on it." : "Installed as a dependency, and nothing currently installed depends on it.")
                        .font(.caption)
                        .foregroundStyle(Color.cleanerSecondaryText)
                }
            }

            Spacer(minLength: 8)

            Text(ByteCountFormatter.cleanerString(from: formula.bytes))
                .font(.callout.weight(.semibold).monospacedDigit())
                .fixedSize()

            Button(isUninstalling ? "Removing…" : "Uninstall…") {
                model.requestUninstall(formula)
            }
            .controlSize(.small)
            .disabled(!formula.canSafelyUninstall || isBusy)
            .help(
                formula.isPinned
                    ? "Pinned formula — unpin with Homebrew first."
                    : (!formula.requiredBy.isEmpty ? "Required by other installed Homebrew formulae." : "Uninstall via brew uninstall")
            )
        }
    }
}
