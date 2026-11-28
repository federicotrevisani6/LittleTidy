import Foundation
import LittleTidyCore
import Testing
@testable import LittleTidy

@MainActor
private final class StubPermissionChecker: SystemInputPermissionChecking {
    var granted: Bool
    var promptResult: Bool
    var openedSettingsCount = 0

    init(granted: Bool, promptResult: Bool = false) {
        self.granted = granted
        self.promptResult = promptResult
    }

    func isGranted() -> Bool { granted }
    func requestWithPrompt() -> Bool {
        granted = promptResult
        return promptResult
    }
    func openPrivacySettings() { openedSettingsCount += 1 }
}

@MainActor
private final class StubInputLock: PhysicalCleaningInputLocking {
    var shouldThrow: Error?
    var startCount = 0
    var stopCount = 0
    var startedConfiguration: PhysicalCleaningConfiguration?
    var onEscapeProgress: (@MainActor (PhysicalCleaningEscapeProgress) -> Void)?
    var onUnlock: (@MainActor () -> Void)?
    var onInterrupted: (@MainActor (PhysicalCleaningEndReason) -> Void)?

    func start(
        configuration: PhysicalCleaningConfiguration,
        onEscapeProgress: @escaping @MainActor (PhysicalCleaningEscapeProgress) -> Void,
        onUnlock: @escaping @MainActor () -> Void,
        onInterrupted: @escaping @MainActor (PhysicalCleaningEndReason) -> Void
    ) throws {
        startCount += 1
        startedConfiguration = configuration
        if let shouldThrow {
            throw shouldThrow
        }
        self.onEscapeProgress = onEscapeProgress
        self.onUnlock = onUnlock
        self.onInterrupted = onInterrupted
    }

    func stop() {
        stopCount += 1
    }
}

@MainActor
private final class StubOverlayPresenter: PhysicalCleaningOverlayPresenting {
    var showCount = 0
    var hideCount = 0
    var updateScreensCount = 0
    var lastState: PhysicalCleaningOverlayState?
    var onHoldUnlock: (@MainActor () -> Void)?

    func show(
        configuration: PhysicalCleaningConfiguration,
        state: PhysicalCleaningOverlayState,
        onHoldUnlock: @escaping @MainActor () -> Void
    ) {
        showCount += 1
        lastState = state
        self.onHoldUnlock = onHoldUnlock
    }

    func updateScreens(
        configuration: PhysicalCleaningConfiguration,
        state: PhysicalCleaningOverlayState,
        onHoldUnlock: @escaping @MainActor () -> Void
    ) {
        updateScreensCount += 1
        lastState = state
        self.onHoldUnlock = onHoldUnlock
    }

    func hide() {
        hideCount += 1
    }
}

@MainActor
private final class StubSleepGuard: PhysicalCleaningSleepGuarding {
    var acquireCount = 0
    var releaseCount = 0

    func acquire() { acquireCount += 1 }
    func release() { releaseCount += 1 }
}

@MainActor
@Suite("PhysicalCleaningController")
struct PhysicalCleaningControllerTests {
    @Test("Standard mode starts without system input permission and tears down cleanly on Escape unlock")
    func standardModeStartAndEscapeUnlock() {
        let permissions = StubPermissionChecker(granted: false)
        let lock = StubInputLock()
        let overlay = StubOverlayPresenter()
        let sleepGuard = StubSleepGuard()

        let controller = PhysicalCleaningController(
            permissionChecker: permissions,
            lockFactory: { _ in lock },
            overlayPresenter: overlay,
            sleepGuard: sleepGuard,
            nowProvider: { 100.0 }
        )

        #expect(controller.configuration.lockMode == .standard)
        #expect(controller.start() == true)
        #expect(controller.isActive == true)
        #expect(lock.startCount == 1)
        #expect(overlay.showCount == 1)
        #expect(sleepGuard.acquireCount == 1)

        // Escape progress propagates to controller and overlay HUD.
        let progress = PhysicalCleaningEscapeProgress(taps: 3, required: 5)
        lock.onEscapeProgress?(progress)
        #expect(controller.escapeProgress == progress)
        #expect(overlay.lastState?.escapeProgress == progress)

        // Unlock tears down lock, overlay, and sleep assertion.
        lock.onUnlock?()
        #expect(controller.isActive == false)
        #expect(controller.lastEndReason == .escapeSequence)
        #expect(lock.stopCount == 1)
        #expect(overlay.hideCount == 1)
        #expect(sleepGuard.releaseCount == 1)

        // Repeated stop is idempotent.
        controller.stop(reason: .manualStop)
        #expect(lock.stopCount == 1)
        #expect(overlay.hideCount == 1)
        #expect(sleepGuard.releaseCount == 1)
    }

    @Test("System-wide mode fails closed when permission is missing without flashing overlays")
    func systemWideFailsClosedWithoutPermission() {
        let permissions = StubPermissionChecker(granted: false)
        let lock = StubInputLock()
        let overlay = StubOverlayPresenter()
        let sleepGuard = StubSleepGuard()

        let controller = PhysicalCleaningController(
            permissionChecker: permissions,
            lockFactory: { _ in lock },
            overlayPresenter: overlay,
            sleepGuard: sleepGuard
        )
        controller.configuration.lockMode = .systemWide

        #expect(controller.start() == false)
        #expect(controller.isActive == false)
        #expect(controller.lastError == .inputPermissionRequired)
        #expect(lock.startCount == 0)
        #expect(overlay.showCount == 0)
        #expect(sleepGuard.acquireCount == 0)
    }

    @Test("System-wide tap failure fails closed and supports one-click Standard Lock fallback")
    func systemWideTapFailureAndFallback() {
        let permissions = StubPermissionChecker(granted: true)
        let failingTapLock = StubInputLock()
        failingTapLock.shouldThrow = PhysicalCleaningStartError.eventTapCreationFailed
        let standardLock = StubInputLock()
        let overlay = StubOverlayPresenter()
        let sleepGuard = StubSleepGuard()

        let controller = PhysicalCleaningController(
            permissionChecker: permissions,
            lockFactory: { mode in
                mode == .systemWide ? failingTapLock : standardLock
            },
            overlayPresenter: overlay,
            sleepGuard: sleepGuard
        )
        controller.configuration.lockMode = .systemWide

        #expect(controller.start() == false)
        #expect(controller.isActive == false)
        #expect(controller.lastError == .eventTapCreationFailed)
        #expect(failingTapLock.stopCount == 1)
        #expect(overlay.showCount == 0)
        #expect(sleepGuard.acquireCount == 0)

        #expect(controller.startWithStandardFallback() == true)
        #expect(controller.configuration.lockMode == .standard)
        #expect(controller.isActive == true)
        #expect(controller.lastError == nil)
        #expect(standardLock.startCount == 1)
        #expect(overlay.showCount == 1)
        #expect(sleepGuard.acquireCount == 1)

        controller.stop(reason: .manualStop)
    }

    @Test("Safety countdown automatically ends cleaning mode when timer expires")
    func safetyTimerExpiresAutomatically() {
        final class Clock: @unchecked Sendable {
            var now: TimeInterval = 500.0
        }
        let clock = Clock()
        let lock = StubInputLock()
        let overlay = StubOverlayPresenter()
        let sleepGuard = StubSleepGuard()

        let controller = PhysicalCleaningController(
            permissionChecker: StubPermissionChecker(granted: false),
            lockFactory: { _ in lock },
            overlayPresenter: overlay,
            sleepGuard: sleepGuard,
            nowProvider: { clock.now }
        )
        controller.configuration.timeoutSeconds = 60

        #expect(controller.start() == true)
        clock.now = 540.0
        controller.tickCountdown()
        #expect(controller.isActive == true)
        #expect(controller.remainingSeconds == 20)

        clock.now = 561.0
        controller.tickCountdown()
        #expect(controller.isActive == false)
        #expect(controller.lastEndReason == .timeoutExpired)
        #expect(overlay.hideCount == 1)
        #expect(sleepGuard.releaseCount == 1)
    }

    @Test("Focus loss and hold-to-unlock both tear down cleanly")
    func focusLossAndHoldToUnlock() {
        let lock = StubInputLock()
        let overlay = StubOverlayPresenter()
        let sleepGuard = StubSleepGuard()

        let controller = PhysicalCleaningController(
            permissionChecker: StubPermissionChecker(granted: false),
            lockFactory: { _ in lock },
            overlayPresenter: overlay,
            sleepGuard: sleepGuard
        )

        #expect(controller.start() == true)
        lock.onInterrupted?(.focusLost)
        #expect(controller.isActive == false)
        #expect(controller.lastEndReason == .focusLost)
        #expect(sleepGuard.releaseCount == 1)

        #expect(controller.start() == true)
        overlay.onHoldUnlock?()
        #expect(controller.isActive == false)
        #expect(controller.lastEndReason == .holdButton)
        #expect(sleepGuard.releaseCount == 2)
    }
}
