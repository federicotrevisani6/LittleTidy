import Foundation
import LittleTidyCore
import Testing

@Suite("PhysicalCleaningGate")
struct PhysicalCleaningGateTests {
    @Test("Suppresses keyboard, modifiers, and media keys while tracking non-repeat Escape taps")
    func suppressesKeyboardAndUnlocksOnFiveEscapes() {
        var gate = PhysicalCleaningGate(configuration: PhysicalCleaningConfiguration())

        // Regular keys, keyUp, flagsChanged, and media/systemDefined keys are always suppressed.
        let r1 = gate.handle(.keyDown(keyCode: 0, isAutoRepeat: false), at: 10.0)
        #expect(r1.action == .suppress)
        #expect(r1.escapeProgress.taps == 0)

        #expect(gate.handle(.keyUp(keyCode: 0), at: 10.1).action == .suppress)
        #expect(gate.handle(.flagsChanged, at: 10.2).action == .suppress)
        #expect(gate.handle(.systemDefined, at: 10.3).action == .suppress)

        // Five distinct Escape presses within 3 seconds unlock.
        for index in 1...4 {
            let step = gate.handle(
                .keyDown(keyCode: PhysicalCleaningGate.escapeKeyCode, isAutoRepeat: false),
                at: 11.0 + Double(index) * 0.3
            )
            #expect(step.action == .suppress)
            #expect(step.escapeProgress == PhysicalCleaningEscapeProgress(taps: index, required: 5))
            // KeyUp between taps must not reset progress.
            let up = gate.handle(.keyUp(keyCode: PhysicalCleaningGate.escapeKeyCode), at: 11.05 + Double(index) * 0.3)
            #expect(up.action == .suppress)
            #expect(up.escapeProgress.taps == index)
        }

        let fifth = gate.handle(
            .keyDown(keyCode: PhysicalCleaningGate.escapeKeyCode, isAutoRepeat: false),
            at: 12.5
        )
        #expect(fifth.action == .unlock)
        #expect(fifth.escapeProgress.isComplete)
        #expect(gate.currentEscapeProgress.taps == 0)
    }

    @Test("Ignores key auto-repeat on Escape so resting a cloth on Esc cannot unlock")
    func ignoresEscapeAutoRepeat() {
        var gate = PhysicalCleaningGate(configuration: PhysicalCleaningConfiguration())

        let first = gate.handle(.keyDown(keyCode: PhysicalCleaningGate.escapeKeyCode, isAutoRepeat: false), at: 5.0)
        #expect(first.action == .suppress)
        #expect(first.escapeProgress.taps == 1)

        for i in 1...10 {
            let repeated = gate.handle(
                .keyDown(keyCode: PhysicalCleaningGate.escapeKeyCode, isAutoRepeat: true),
                at: 5.0 + Double(i) * 0.05
            )
            #expect(repeated.action == .suppress)
            #expect(repeated.escapeProgress.taps == 1)
        }
    }

    @Test("Any non-Escape key resets Escape progress so cloth wiping never accumulates accidental taps")
    func nonEscapeKeyResetsProgress() {
        var gate = PhysicalCleaningGate(configuration: PhysicalCleaningConfiguration())

        _ = gate.handle(.keyDown(keyCode: PhysicalCleaningGate.escapeKeyCode, isAutoRepeat: false), at: 1.0)
        _ = gate.handle(.keyDown(keyCode: PhysicalCleaningGate.escapeKeyCode, isAutoRepeat: false), at: 1.2)
        #expect(gate.currentEscapeProgress.taps == 2)

        let otherKey = gate.handle(.keyDown(keyCode: 18, isAutoRepeat: false), at: 1.3)
        #expect(otherKey.action == .suppress)
        #expect(otherKey.escapeProgress.taps == 0)
    }

    @Test("Expired Escape taps fall out of the rolling time window")
    func expiresOldEscapeTaps() {
        var gate = PhysicalCleaningGate(
            configuration: PhysicalCleaningConfiguration(unlockEscapeTapCount: 3, unlockEscapeWindowSeconds: 2.0)
        )

        _ = gate.handle(.keyDown(keyCode: PhysicalCleaningGate.escapeKeyCode, isAutoRepeat: false), at: 10.0)
        _ = gate.handle(.keyDown(keyCode: PhysicalCleaningGate.escapeKeyCode, isAutoRepeat: false), at: 10.5)
        #expect(gate.currentEscapeProgress.taps == 2)

        // At t = 13.0 both earlier taps are older than 2.0s, so this counts as tap 1/3.
        let later = gate.handle(.keyDown(keyCode: PhysicalCleaningGate.escapeKeyCode, isAutoRepeat: false), at: 13.0)
        #expect(later.action == .suppress)
        #expect(later.escapeProgress.taps == 1)
    }

    @Test("Pointer events pass through unless lockTrackpad is enabled")
    func pointerEventsRespectLockTrackpad() {
        var keyboardOnly = PhysicalCleaningGate(configuration: PhysicalCleaningConfiguration(lockTrackpad: false))
        #expect(keyboardOnly.handle(.pointer, at: 1.0).action == .passThrough)

        var bothLocked = PhysicalCleaningGate(configuration: PhysicalCleaningConfiguration(lockTrackpad: true))
        #expect(bothLocked.handle(.pointer, at: 1.0).action == .suppress)
    }

    @Test("Standard mode requires no system input permission; System-Wide mode fails closed without it")
    func validatesStartPermissionByLockMode() {
        let standardConfig = PhysicalCleaningConfiguration(lockMode: .standard)
        if case .failure = PhysicalCleaningGate.validateStart(
            configuration: standardConfig,
            systemInputPermissionGranted: false
        ) {
            Issue.record("Standard lock mode must not require system input permission")
        }

        let systemWideConfig = PhysicalCleaningConfiguration(lockMode: .systemWide)
        if case .failure(let error) = PhysicalCleaningGate.validateStart(
            configuration: systemWideConfig,
            systemInputPermissionGranted: false
        ) {
            #expect(error == .inputPermissionRequired)
        } else {
            Issue.record("System-Wide lock mode must fail closed without system input permission")
        }

        if case .failure = PhysicalCleaningGate.validateStart(
            configuration: systemWideConfig,
            systemInputPermissionGranted: true
        ) {
            Issue.record("System-Wide lock mode should succeed when permission is granted")
        }
    }

    @Test("Clamps timeout to safe finite bounds and computes countdown accurately")
    func clampsTimeoutAndComputesCountdown() {
        let tooShort = PhysicalCleaningConfiguration(timeoutSeconds: 0)
        #expect(tooShort.timeoutSeconds == PhysicalCleaningConfiguration.minimumTimeoutSeconds)

        let tooLong = PhysicalCleaningConfiguration(timeoutSeconds: 99_999)
        #expect(tooLong.timeoutSeconds == PhysicalCleaningConfiguration.maximumTimeoutSeconds)

        #expect(PhysicalCleaningGate.remainingSeconds(startedAt: 100, now: 100, timeoutSeconds: 180) == 180)
        #expect(PhysicalCleaningGate.remainingSeconds(startedAt: 100, now: 145.2, timeoutSeconds: 180) == 135)
        #expect(PhysicalCleaningGate.remainingSeconds(startedAt: 100, now: 280.1, timeoutSeconds: 180) == 0)
        #expect(PhysicalCleaningConfiguration.formatCountdown(seconds: 125) == "2:05")
    }
}
