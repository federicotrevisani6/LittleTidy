//
//  UpdaterManager.swift
//  LittleTidy
//
//  Manages Sparkle auto-update lifecycle.
//  Uses ObservableObject (not @Observable) because we need the Combine
//  publisher bridge from Sparkle's KVO-based canCheckForUpdates.
//

import AppKit
import Combine
import Foundation
import Observation
import Sparkle

@MainActor
@Observable
final class UpdaterManager: NSObject {
    static let shared = UpdaterManager()

    @ObservationIgnored private let controller: SPUStandardUpdaterController
    @ObservationIgnored private var canCheckCancellable: AnyCancellable?

    var canCheckForUpdates = false

    var automaticallyChecksForUpdates: Bool {
        didSet {
            guard controller.updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates else { return }
            controller.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }

    private override init() {
        // startingUpdater: false -- we call start() explicitly in applicationDidFinishLaunching.
        controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
        super.init()

        canCheckCancellable = controller.updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] value in
                self?.canCheckForUpdates = value
            }
    }

    /// Call from applicationDidFinishLaunching to begin the automatic update schedule.
    func start() {
        #if DEBUG
        // Never check for updates in debug builds.
        return
        #else
        controller.startUpdater()
        #endif
    }

    /// Manually trigger an update check.
    func checkForUpdates() {
        #if DEBUG
        return
        #else
        controller.checkForUpdates(nil)
        #endif
    }
}
