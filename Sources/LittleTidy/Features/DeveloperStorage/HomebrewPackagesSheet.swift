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
    var searchText = ""
    var isLoading = false
    var isUninstallingFormula: String?
    var errorMessage: String?
    var statusMessage: String?

    @ObservationIgnored private let inspector = HomebrewPackageInspector()

    var filteredFamilies: [HomebrewVersionedFamily] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return inventory.versionedFamilies }
        return inventory.versionedFamilies.filter { family in
            family.family.localizedCaseInsensitiveContains(query)
                || family.formulae.contains { $0.name.localizedCaseInsensitiveContains(query) }
        }
    }

    var filteredFormulae: [HomebrewFormulaInfo] {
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

struct HomebrewPackagesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var model = HomebrewPackagesStore()
    @State private var pendingUninstall: HomebrewFormulaInfo?
    let onDidMutate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Homebrew Packages")
                        .font(.title2.bold())
                    Text("Spot side-by-side versioned formulae (like python@3.11 / 3.12 / 3.13), pinned packages, and standalone installs. Removal runs through `brew uninstall` without --force.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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

                TextField("Filter formulae…", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 170)
            }

            if model.inventory.totalCellarBytes > 0 {
                Text("Total Cellar size across \(model.inventory.formulae.count) formulae: \(ByteCountFormatter.cleanerString(from: model.inventory.totalCellarBytes))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let status = model.statusMessage {
                Label(status, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(Color.cleanerSuccess)
                    .padding(10)
                    .cleanerSubtleSurface()
            }

            if let error = model.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(Color.cleanerDanger)
                    .padding(10)
                    .cleanerSubtleSurface()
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
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if model.selectedTab == .versioned {
                            if model.filteredFamilies.isEmpty {
                                ContentUnavailableView(
                                    "No side-by-side versions found",
                                    systemImage: "checkmark.circle",
                                    description: Text("You do not have multiple versioned formulae (like python@3.11 and python@3.12) installed side by side.")
                                )
                            } else {
                                ForEach(model.filteredFamilies, id: \.rowID) { family in
                                    VStack(alignment: .leading, spacing: 8) {
                                        HStack {
                                            Text("\(family.family) (\(family.formulae.count) installed)")
                                                .font(.headline)
                                            Spacer()
                                            Text(ByteCountFormatter.cleanerString(from: family.totalBytes))
                                                .font(.callout.bold().monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                        ForEach(family.formulae, id: \.rowID) { formula in
                                            HomebrewFormulaRow(
                                                formula: formula,
                                                isUninstalling: model.isUninstallingFormula == formula.name,
                                                isBusy: model.isUninstallingFormula != nil,
                                                pendingUninstall: $pendingUninstall
                                            )
                                        }
                                    }
                                    .padding(12)
                                    .cleanerSurface()
                                }
                            }
                        } else if model.filteredFormulae.isEmpty {
                            ContentUnavailableView(
                                "No matching formulae",
                                systemImage: "shippingbox",
                                description: Text("Try another tab or clear the search filter.")
                            )
                        } else {
                            ForEach(model.filteredFormulae, id: \.rowID) { formula in
                                HomebrewFormulaRow(
                                    formula: formula,
                                    isUninstalling: model.isUninstallingFormula == formula.name,
                                    isBusy: model.isUninstallingFormula != nil,
                                    pendingUninstall: $pendingUninstall
                                )
                                .padding(12)
                                .cleanerSurface()
                            }
                        }
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 820, height: 600)
        .task { await model.load() }
        .confirmationDialog(
            "Uninstall \(pendingUninstall?.name ?? "formula") via Homebrew?",
            isPresented: Binding(
                get: { pendingUninstall != nil },
                set: { if !$0 { pendingUninstall = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Run brew uninstall", role: .destructive) {
                guard let target = pendingUninstall else { return }
                pendingUninstall = nil
                Task {
                    let changed = await model.uninstall(target)
                    if changed { onDidMutate() }
                }
            }
            Button("Cancel", role: .cancel) { pendingUninstall = nil }
        } message: {
            if let target = pendingUninstall {
                Text("Runs `brew uninstall \(target.name)` (never uses --force). Frees roughly \(ByteCountFormatter.cleanerString(from: target.bytes)). You can reinstall it anytime with Homebrew.")
            }
        }
    }
}

private struct HomebrewFormulaRow: View {
    let formula: HomebrewFormulaInfo
    let isUninstalling: Bool
    let isBusy: Bool
    @Binding var pendingUninstall: HomebrewFormulaInfo?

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
                    Text("Pinned formulae are skipped by brew cleanup. Unpin with `brew unpin \(formula.name)` before uninstalling.")
                        .font(.caption)
                        .foregroundStyle(Color.cleanerWarning)
                } else {
                    Text(formula.installedOnRequest ? "Installed directly by you. Nothing else in Homebrew depends on it." : "Installed as a dependency, and nothing currently installed depends on it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            Text(ByteCountFormatter.cleanerString(from: formula.bytes))
                .font(.callout.bold().monospacedDigit())

            Button(isUninstalling ? "Removing…" : "Uninstall…") {
                pendingUninstall = formula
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
