import AppKit
import Foundation
import IOKit.pwr_mgt
import LittleTidyCore
import Observation
import SwiftUI

@MainActor
protocol PhysicalCleaningSleepGuarding: AnyObject {
    func acquire()
    func release()
}

@MainActor
final class IOPMDisplaySleepGuard: PhysicalCleaningSleepGuarding {
    private var assertionID: IOPMAssertionID = 0
    private var isActive = false

    func acquire() {
        guard !isActive else { return }
        var id: IOPMAssertionID = 0
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "LittleTidy Physical Cleaning Mode" as CFString,
            &id
        )
        if status == kIOReturnSuccess {
            assertionID = id
            isActive = true
        }
    }

    func release() {
        guard isActive else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        isActive = false
    }
}

@MainActor
@Observable
final class PhysicalCleaningOverlayState {
    var configuration: PhysicalCleaningConfiguration
    var remainingSeconds: Int
    var escapeProgress: PhysicalCleaningEscapeProgress
    var isDimmed: Bool = false

    init(
        configuration: PhysicalCleaningConfiguration,
        remainingSeconds: Int,
        escapeProgress: PhysicalCleaningEscapeProgress
    ) {
        self.configuration = configuration
        self.remainingSeconds = remainingSeconds
        self.escapeProgress = escapeProgress
    }
}

@MainActor
protocol PhysicalCleaningOverlayPresenting: AnyObject {
    func show(
        configuration: PhysicalCleaningConfiguration,
        state: PhysicalCleaningOverlayState,
        onHoldUnlock: @escaping @MainActor () -> Void
    )
    func updateScreens(
        configuration: PhysicalCleaningConfiguration,
        state: PhysicalCleaningOverlayState,
        onHoldUnlock: @escaping @MainActor () -> Void
    )
    func hide()
}

private final class CleaningKeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class BlackoutOverlayPresenter: PhysicalCleaningOverlayPresenting {
    private var windows: [NSWindow] = []
    private var isCursorHidden = false

    func show(
        configuration: PhysicalCleaningConfiguration,
        state: PhysicalCleaningOverlayState,
        onHoldUnlock: @escaping @MainActor () -> Void
    ) {
        hide()

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        if configuration.blackoutScreens {
            let primaryScreen = NSScreen.main ?? screens[0]
            for screen in screens {
                let isPrimary = screen == primaryScreen
                let window = CleaningKeyWindow(
                    contentRect: screen.frame,
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                window.setFrame(screen.frame, display: true)
                window.backgroundColor = .black
                window.isOpaque = true
                window.hasShadow = false
                window.level = .screenSaver
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                window.isReleasedWhenClosed = false
                window.ignoresMouseEvents = configuration.lockTrackpad || !isPrimary
                disableDirectTouchSystemGesturesIfAvailable(on: window)

                if isPrimary {
                    let action = HoldUnlockAction(perform: onHoldUnlock)
                    let rootView = BlackoutPrimaryHUDView(state: state, unlockAction: action)
                    window.contentView = NSHostingView(rootView: rootView)
                } else {
                    let blankView = NSView(frame: screen.frame)
                    blankView.wantsLayer = true
                    blankView.layer?.backgroundColor = NSColor.black.cgColor
                    window.contentView = blankView
                }

                if isPrimary {
                    window.makeKeyAndOrderFront(nil)
                } else {
                    window.orderFrontRegardless()
                }
                windows.append(window)
            }

            if configuration.lockTrackpad && !isCursorHidden {
                NSCursor.hide()
                isCursorHidden = true
            }
        } else {
            let screen = NSScreen.main ?? screens[0]
            let panelSize = NSSize(width: 430, height: configuration.lockTrackpad ? 92 : 128)
            let origin = NSPoint(
                x: screen.visibleFrame.midX - panelSize.width / 2,
                y: screen.visibleFrame.minY + 36
            )
            let window = CleaningKeyWindow(
                contentRect: NSRect(origin: origin, size: panelSize),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = true
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.isReleasedWhenClosed = false
            disableDirectTouchSystemGesturesIfAvailable(on: window)
            window.contentView = NSHostingView(
                rootView: FloatingCleaningHUDView(state: state, unlockAction: HoldUnlockAction(perform: onHoldUnlock))
            )
            window.makeKeyAndOrderFront(nil)
            windows.append(window)
        }
    }

    func updateScreens(
        configuration: PhysicalCleaningConfiguration,
        state: PhysicalCleaningOverlayState,
        onHoldUnlock: @escaping @MainActor () -> Void
    ) {
        guard !windows.isEmpty else { return }
        show(configuration: configuration, state: state, onHoldUnlock: onHoldUnlock)
    }

    func hide() {
        for window in windows {
            window.orderOut(nil)
            window.close()
        }
        windows.removeAll()

        if isCursorHidden {
            NSCursor.unhide()
            isCursorHidden = false
        }
    }

    private func disableDirectTouchSystemGesturesIfAvailable(on window: NSWindow) {
        if #available(macOS 27.3, *) {
            let selector = NSSelectorFromString("setDisablesDirectTouchSystemGestures:")
            if window.responds(to: selector) {
                window.setValue(true, forKey: "disablesDirectTouchSystemGestures")
            }
        }
    }
}

// MARK: - Overlay SwiftUI Views

private struct HoldUnlockAction: Equatable {
    let id = UUID()
    let perform: @MainActor () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }

    @MainActor
    func callAsFunction() {
        perform()
    }
}

private struct BlackoutPrimaryHUDView: View {
    let state: PhysicalCleaningOverlayState
    let unlockAction: HoldUnlockAction

    private var hudOpacity: Double {
        if state.escapeProgress.taps > 0 {
            return 0.82
        }
        return state.isDimmed ? 0.24 : 0.56
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack {
                Spacer()

                VStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: state.configuration.lockTrackpad ? "lock.fill" : "keyboard")
                            .font(.caption.weight(.semibold))
                        Text(state.configuration.lockTrackpad ? "Keyboard & trackpad locked" : "Keyboard locked")
                            .font(.subheadline.weight(.medium))
                        Text("·")
                        Text(PhysicalCleaningConfiguration.formatCountdown(seconds: state.remainingSeconds))
                            .font(.subheadline.monospacedDigit())
                    }
                    .foregroundStyle(.white)

                    VStack(spacing: 6) {
                        Text("Press Esc \(state.escapeProgress.required)× to unlock")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.85))

                        EscapeProgressDots(progress: state.escapeProgress)
                    }

                    if !state.configuration.lockTrackpad {
                        HoldToUnlockButton(
                            duration: PhysicalCleaningConfiguration.defaultHoldToUnlockSeconds,
                            unlockAction: unlockAction
                        )
                        .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 16)
                .opacity(hudOpacity)
                .animation(.easeInOut(duration: 0.25), value: hudOpacity)
                .padding(.bottom, 42)
            }
        }
    }
}

private struct FloatingCleaningHUDView: View {
    let state: PhysicalCleaningOverlayState
    let unlockAction: HoldUnlockAction

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(Color.accentColor)
                Text(state.configuration.lockTrackpad ? "Keyboard & trackpad locked" : "Keyboard locked")
                    .font(.headline)
                Spacer()
                Text(PhysicalCleaningConfiguration.formatCountdown(seconds: state.remainingSeconds))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Text("Press Esc \(state.escapeProgress.required)× to unlock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                EscapeProgressDots(progress: state.escapeProgress)
            }

            if !state.configuration.lockTrackpad {
                HoldToUnlockButton(
                    duration: PhysicalCleaningConfiguration.defaultHoldToUnlockSeconds,
                    unlockAction: unlockAction
                )
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(.white.opacity(0.16), lineWidth: 1)
        )
        .environment(\.colorScheme, .dark)
    }
}

private struct EscapeProgressDot: Identifiable {
    let id: Int
    let isFilled: Bool
}

private struct EscapeProgressDots: View {
    let progress: PhysicalCleaningEscapeProgress

    private var dots: [EscapeProgressDot] {
        (0..<progress.required).map { index in
            EscapeProgressDot(id: index, isFilled: index < progress.taps)
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(dots) { dot in
                Circle()
                    .fill(dot.isFilled ? Color.white : Color.white.opacity(0.25))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Escape unlock progress \(progress.taps) of \(progress.required)")
    }
}

private struct HoldToUnlockButton: View {
    let duration: TimeInterval
    let unlockAction: HoldUnlockAction

    @State private var isPressing = false
    @State private var progress: Double = 0
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(.white.opacity(0.12))
            Capsule()
                .fill(.white.opacity(0.32))
                .scaleEffect(x: progress, y: 1, anchor: .leading)
            Label {
                Text(isPressing ? "Keep holding…" : "Hold to Unlock")
                    .font(.caption.weight(.medium))
            } icon: {
                Image(systemName: "lock.open")
                    .font(.caption.weight(.semibold))
            }
            .labelIconToTitleSpacing(6)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
        }
        .frame(width: 158, height: 30)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 1))
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !isPressing else { return }
                    beginHold()
                }
                .onEnded { _ in
                    cancelHold()
                }
        )
        .onDisappear {
            cancelHold()
        }
    }

    private func beginHold() {
        isPressing = true
        progress = 0
        let startedAt = Date()
        holdTask?.cancel()
        holdTask = Task { @MainActor in
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(startedAt)
                progress = min(1.0, elapsed / duration)
                if elapsed >= duration {
                    isPressing = false
                    unlockAction()
                    return
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
        }
    }

    private func cancelHold() {
        holdTask?.cancel()
        holdTask = nil
        isPressing = false
        progress = 0
    }
}
