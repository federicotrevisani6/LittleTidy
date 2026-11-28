import AppKit
import Foundation
import LittleTidyCore
import Observation

@MainActor
@Observable
final class PhysicalCleaningController {
    static let shared = PhysicalCleaningController()

    var configuration = PhysicalCleaningConfiguration()
    var showSetupSheet = false

    private(set) var isActive = false
    private(set) var remainingSeconds = PhysicalCleaningConfiguration.defaultTimeoutSeconds
    private(set) var escapeProgress = PhysicalCleaningEscapeProgress(
        taps: 0,
        required: PhysicalCleaningConfiguration.defaultEscapeTapCount
    )
    private(set) var hasSystemInputPermission = false
    private(set) var lastEndReason: PhysicalCleaningEndReason?
    private(set) var lastError: PhysicalCleaningStartError?

    @ObservationIgnored private let permissionChecker: SystemInputPermissionChecking
    @ObservationIgnored private let lockFactory: @MainActor (PhysicalCleaningLockMode) -> PhysicalCleaningInputLocking
    @ObservationIgnored private let overlayPresenter: PhysicalCleaningOverlayPresenting
    @ObservationIgnored private let sleepGuard: PhysicalCleaningSleepGuarding
    @ObservationIgnored private let nowProvider: @Sendable () -> TimeInterval

    @ObservationIgnored private var activeLock: PhysicalCleaningInputLocking?
    @ObservationIgnored private var overlayState: PhysicalCleaningOverlayState?
    @ObservationIgnored private var startedAtUptime: TimeInterval = 0
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var dimTask: Task<Void, Never>?
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var appObservers: [NSObjectProtocol] = []

    init(
        permissionChecker: SystemInputPermissionChecking = SystemInputPermissionChecker(),
        lockFactory: @escaping @MainActor (PhysicalCleaningLockMode) -> PhysicalCleaningInputLocking = { mode in
            switch mode {
            case .standard: LocalKioskInputLock()
            case .systemWide: SystemWideEventTapLock()
            }
        },
        overlayPresenter: PhysicalCleaningOverlayPresenting = BlackoutOverlayPresenter(),
        sleepGuard: PhysicalCleaningSleepGuarding = IOPMDisplaySleepGuard(),
        nowProvider: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.permissionChecker = permissionChecker
        self.lockFactory = lockFactory
        self.overlayPresenter = overlayPresenter
        self.sleepGuard = sleepGuard
        self.nowProvider = nowProvider
        self.hasSystemInputPermission = permissionChecker.isGranted()
    }

    func refreshPermissionStatus() {
        hasSystemInputPermission = permissionChecker.isGranted()
    }

    func requestSystemInputPermission() {
        hasSystemInputPermission = permissionChecker.requestWithPrompt()
    }

    func openSystemInputPrivacySettings() {
        permissionChecker.openPrivacySettings()
    }

    func clearStatusMessages() {
        lastError = nil
        lastEndReason = nil
    }

    @discardableResult
    func start() -> Bool {
        guard !isActive else { return true }

        refreshPermissionStatus()
        lastError = nil

        switch PhysicalCleaningGate.validateStart(
            configuration: configuration,
            systemInputPermissionGranted: hasSystemInputPermission
        ) {
        case .failure(let error):
            lastError = error
            return false
        case .success:
            break
        }

        let sessionConfig = configuration
        let initialProgress = PhysicalCleaningEscapeProgress(
            taps: 0,
            required: sessionConfig.unlockEscapeTapCount
        )
        let state = PhysicalCleaningOverlayState(
            configuration: sessionConfig,
            remainingSeconds: sessionConfig.timeoutSeconds,
            escapeProgress: initialProgress
        )

        NSApp.activate(ignoringOtherApps: true)

        let lock = lockFactory(sessionConfig.lockMode)
        do {
            try lock.start(
                configuration: sessionConfig,
                onEscapeProgress: { [weak self] progress in
                    self?.handleEscapeProgress(progress)
                },
                onUnlock: { [weak self] in
                    self?.stop(reason: .escapeSequence)
                },
                onInterrupted: { [weak self] reason in
                    self?.stop(reason: reason)
                }
            )
        } catch let error as PhysicalCleaningStartError {
            lock.stop()
            lastError = error
            return false
        } catch {
            lock.stop()
            lastError = .eventTapCreationFailed
            return false
        }

        activeLock = lock
        overlayState = state
        isActive = true
        showSetupSheet = false
        lastEndReason = nil
        escapeProgress = initialProgress
        remainingSeconds = sessionConfig.timeoutSeconds
        startedAtUptime = nowProvider()

        sleepGuard.acquire()
        overlayPresenter.show(configuration: sessionConfig, state: state) { [weak self] in
            self?.stop(reason: .holdButton)
        }

        installLifecycleObservers()
        startTimers(timeoutSeconds: sessionConfig.timeoutSeconds)
        return true
    }

    @discardableResult
    func startWithStandardFallback() -> Bool {
        configuration.lockMode = .standard
        return start()
    }

    func stop(reason: PhysicalCleaningEndReason) {
        guard isActive || activeLock != nil else { return }

        countdownTask?.cancel()
        countdownTask = nil
        dimTask?.cancel()
        dimTask = nil

        removeLifecycleObservers()

        activeLock?.stop()
        activeLock = nil

        overlayPresenter.hide()
        overlayState = nil

        sleepGuard.release()

        isActive = false
        remainingSeconds = 0
        escapeProgress = PhysicalCleaningEscapeProgress(
            taps: 0,
            required: configuration.unlockEscapeTapCount
        )
        lastEndReason = reason
    }

    // MARK: - Internal helpers (visible for tests)

    func tickCountdown() {
        guard isActive else { return }
        let remaining = PhysicalCleaningGate.remainingSeconds(
            startedAt: startedAtUptime,
            now: nowProvider(),
            timeoutSeconds: configuration.timeoutSeconds
        )
        remainingSeconds = remaining
        overlayState?.remainingSeconds = remaining

        if remaining <= 0 {
            stop(reason: .timeoutExpired)
        }
    }

    private func handleEscapeProgress(_ progress: PhysicalCleaningEscapeProgress) {
        escapeProgress = progress
        overlayState?.escapeProgress = progress
    }

    private func startTimers(timeoutSeconds: Int) {
        countdownTask?.cancel()
        countdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.isActive else { return }
                self.tickCountdown()
            }
        }

        dimTask?.cancel()
        dimTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.isActive else { return }
            self.overlayState?.isDimmed = true
        }
    }

    private func installLifecycleObservers() {
        removeLifecycleObservers()

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.stop(reason: .systemSleep)
                }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.stop(reason: .systemSleep)
                }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.sessionDidResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.stop(reason: .sessionResigned)
                }
            }
        )

        let defaultCenter = NotificationCenter.default
        appObservers.append(
            defaultCenter.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isActive, let state = self.overlayState else { return }
                    self.overlayPresenter.updateScreens(
                        configuration: state.configuration,
                        state: state
                    ) { [weak self] in
                        self?.stop(reason: .holdButton)
                    }
                }
            }
        )
        appObservers.append(
            defaultCenter.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.stop(reason: .applicationTerminating)
                }
            }
        )
    }

    private func removeLifecycleObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()

        let defaultCenter = NotificationCenter.default
        for observer in appObservers {
            defaultCenter.removeObserver(observer)
        }
        appObservers.removeAll()
    }
}
