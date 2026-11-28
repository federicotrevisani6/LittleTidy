import AppKit
import CoreGraphics
import Foundation
import LittleTidyCore

@MainActor
protocol PhysicalCleaningInputLocking: AnyObject {
    func start(
        configuration: PhysicalCleaningConfiguration,
        onEscapeProgress: @escaping @MainActor (PhysicalCleaningEscapeProgress) -> Void,
        onUnlock: @escaping @MainActor () -> Void,
        onInterrupted: @escaping @MainActor (PhysicalCleaningEndReason) -> Void
    ) throws

    func stop()
}

/// Captures keyboard (and optionally trackpad) input while LittleTidy is frontmost using AppKit's
/// native kiosk presentation options and a local event monitor.
///
/// Requires zero extra macOS privacy permissions (no Accessibility or System & App Protection Override),
/// and fails safe by ending the session if another system UI takes focus.
@MainActor
final class LocalKioskInputLock: PhysicalCleaningInputLocking {
    private var localMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private var previousPresentationOptions: NSApplication.PresentationOptions?
    private var gate: PhysicalCleaningGate?
    private var lastReportedProgress: PhysicalCleaningEscapeProgress?

    func start(
        configuration: PhysicalCleaningConfiguration,
        onEscapeProgress: @escaping @MainActor (PhysicalCleaningEscapeProgress) -> Void,
        onUnlock: @escaping @MainActor () -> Void,
        onInterrupted: @escaping @MainActor (PhysicalCleaningEndReason) -> Void
    ) throws {
        stop()

        let initialGate = PhysicalCleaningGate(configuration: configuration)
        self.gate = initialGate
        self.lastReportedProgress = initialGate.currentEscapeProgress

        // Kiosk presentation options require .hideDock/.autoHideDock when disabling process switching.
        // Intentionally omit .disableForceQuit so macOS Force Quit remains an OS-level escape hatch.
        previousPresentationOptions = NSApp.presentationOptions
        NSApp.presentationOptions = [
            .hideDock,
            .hideMenuBar,
            .disableProcessSwitching,
            .disableHideApplication,
            .disableAppleMenu
        ]

        var mask: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged, .systemDefined]
        if configuration.lockTrackpad {
            mask.formUnion([
                .leftMouseDown, .leftMouseUp,
                .rightMouseDown, .rightMouseUp,
                .otherMouseDown, .otherMouseUp,
                .mouseMoved,
                .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                .scrollWheel,
                .magnify, .swipe, .rotate,
                .beginGesture, .endGesture, .smartMagnify, .pressure
            ])
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard let self, var currentGate = self.gate else { return event }
            let kind = Self.eventKind(from: event)
            let result = currentGate.handle(kind, at: ProcessInfo.processInfo.systemUptime)
            self.gate = currentGate

            if self.lastReportedProgress != result.escapeProgress {
                self.lastReportedProgress = result.escapeProgress
                onEscapeProgress(result.escapeProgress)
            }

            switch result.action {
            case .suppress:
                return nil
            case .unlock:
                Task { @MainActor in
                    onUnlock()
                }
                return nil
            case .passThrough:
                return event
            }
        }

        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { _ in
            Task { @MainActor in
                onInterrupted(.focusLost)
            }
        }
    }

    func stop() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
        if let previousPresentationOptions {
            NSApp.presentationOptions = previousPresentationOptions
            self.previousPresentationOptions = nil
        }
        gate = nil
        lastReportedProgress = nil
    }

    private static func eventKind(from event: NSEvent) -> PhysicalCleaningEventKind {
        switch event.type {
        case .keyDown:
            return .keyDown(keyCode: event.keyCode, isAutoRepeat: event.isARepeat)
        case .keyUp:
            return .keyUp(keyCode: event.keyCode)
        case .flagsChanged:
            return .flagsChanged
        case .systemDefined:
            return .systemDefined
        case .leftMouseDown, .leftMouseUp,
             .rightMouseDown, .rightMouseUp,
             .otherMouseDown, .otherMouseUp,
             .mouseMoved,
             .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
             .scrollWheel,
             .magnify, .swipe, .rotate,
             .beginGesture, .endGesture, .smartMagnify, .pressure:
            return .pointer
        default:
            return .other
        }
    }
}

/// Optional system-wide input lock using `CGEvent.tapCreate` to also intercept hardware media/brightness
/// keys (`NX_SYSDEFINED`) and global shortcuts (such as Spotlight).
///
/// Requires macOS input control permission (Accessibility, or System & App Protection Override on macOS 27.3+).
@MainActor
final class SystemWideEventTapLock: PhysicalCleaningInputLocking {
    private final class TapContext: @unchecked Sendable {
        private let lock = NSLock()
        private var gate: PhysicalCleaningGate
        private var lastProgress: PhysicalCleaningEscapeProgress
        var machPort: CFMachPort?

        let onEscapeProgress: @MainActor (PhysicalCleaningEscapeProgress) -> Void
        let onUnlock: @MainActor () -> Void
        let onInterrupted: @MainActor (PhysicalCleaningEndReason) -> Void

        init(
            configuration: PhysicalCleaningConfiguration,
            onEscapeProgress: @escaping @MainActor (PhysicalCleaningEscapeProgress) -> Void,
            onUnlock: @escaping @MainActor () -> Void,
            onInterrupted: @escaping @MainActor (PhysicalCleaningEndReason) -> Void
        ) {
            let initial = PhysicalCleaningGate(configuration: configuration)
            self.gate = initial
            self.lastProgress = initial.currentEscapeProgress
            self.onEscapeProgress = onEscapeProgress
            self.onUnlock = onUnlock
            self.onInterrupted = onInterrupted
        }

        func handle(_ kind: PhysicalCleaningEventKind, at timestamp: TimeInterval) -> PhysicalCleaningEventAction {
            lock.lock()
            let result = gate.handle(kind, at: timestamp)
            let progressChanged = result.escapeProgress != lastProgress
            if progressChanged {
                lastProgress = result.escapeProgress
            }
            lock.unlock()

            if progressChanged {
                let progress = result.escapeProgress
                let callback = onEscapeProgress
                DispatchQueue.main.async {
                    callback(progress)
                }
            }

            if result.action == .unlock {
                let callback = onUnlock
                DispatchQueue.main.async {
                    callback()
                }
            }

            return result.action
        }

        func handleDisabledByUserInput() {
            let callback = onInterrupted
            DispatchQueue.main.async {
                callback(.tapDisabledBySystem)
            }
        }
    }

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var context: TapContext?
    private var previousPresentationOptions: NSApplication.PresentationOptions?

    func start(
        configuration: PhysicalCleaningConfiguration,
        onEscapeProgress: @escaping @MainActor (PhysicalCleaningEscapeProgress) -> Void,
        onUnlock: @escaping @MainActor () -> Void,
        onInterrupted: @escaping @MainActor (PhysicalCleaningEndReason) -> Void
    ) throws {
        stop()

        let mask = Self.eventMask(lockTrackpad: configuration.lockTrackpad)
        let tapContext = TapContext(
            configuration: configuration,
            onEscapeProgress: onEscapeProgress,
            onUnlock: onUnlock,
            onInterrupted: onInterrupted
        )

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else {
                return Unmanaged.passUnretained(event)
            }
            let ctx = Unmanaged<TapContext>.fromOpaque(userInfo).takeUnretainedValue()

            if type == .tapDisabledByTimeout {
                if let port = ctx.machPort {
                    CGEvent.tapEnable(tap: port, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            if type == .tapDisabledByUserInput {
                ctx.handleDisabledByUserInput()
                return Unmanaged.passUnretained(event)
            }

            let kind = SystemWideEventTapLock.eventKind(type: type, event: event)
            let action = ctx.handle(kind, at: ProcessInfo.processInfo.systemUptime)

            switch action {
            case .suppress, .unlock:
                return nil
            case .passThrough:
                return Unmanaged.passUnretained(event)
            }
        }

        // Prefer .cghidEventTap at head so LittleTidy intercepts NX_SYSDEFINED brightness/volume/media
        // keys before macOS BezelServices and third-party HUD tools (such as AirBuddy or BetterDisplay).
        // Fall back to .cgSessionEventTap if HID tap creation is unavailable on the current system.
        let userInfo = Unmanaged.passUnretained(tapContext).toOpaque()
        let createdPort = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: userInfo
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: userInfo
        )

        guard let port = createdPort else {
            throw PhysicalCleaningStartError.eventTapCreationFailed
        }

        tapContext.machPort = port
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            throw PhysicalCleaningStartError.eventTapCreationFailed
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)

        self.context = tapContext
        self.eventTap = port
        self.runLoopSource = source

        previousPresentationOptions = NSApp.presentationOptions
        NSApp.presentationOptions = [
            .hideDock,
            .hideMenuBar,
            .disableProcessSwitching,
            .disableHideApplication,
            .disableAppleMenu
        ]
    }

    func stop() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            if let runLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            }
            CFMachPortInvalidate(eventTap)
        }
        eventTap = nil
        runLoopSource = nil
        context?.machPort = nil
        context = nil

        if let previousPresentationOptions {
            NSApp.presentationOptions = previousPresentationOptions
            self.previousPresentationOptions = nil
        }
    }

    private static func eventMask(lockTrackpad: Bool) -> CGEventMask {
        var mask: CGEventMask = 0
        mask |= (1 << CGEventType.keyDown.rawValue)
        mask |= (1 << CGEventType.keyUp.rawValue)
        mask |= (1 << CGEventType.flagsChanged.rawValue)
        // NX_SYSDEFINED (14): media, brightness, volume, Mission Control, keyboard backlight keys.
        mask |= (1 << 14)

        if lockTrackpad {
            let pointerTypes: [CGEventType] = [
                .leftMouseDown, .leftMouseUp,
                .rightMouseDown, .rightMouseUp,
                .otherMouseDown, .otherMouseUp,
                .mouseMoved,
                .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                .scrollWheel
            ]
            for type in pointerTypes {
                mask |= (1 << type.rawValue)
            }
            // Trackpad gesture raw event types (rotate, begin/end gesture, gesture, magnify, swipe, smartMagnify, pressure).
            for raw: UInt32 in [18, 19, 20, 29, 30, 31, 32, 34] {
                mask |= (1 << raw)
            }
        }

        return mask
    }

    private static func eventKind(type: CGEventType, event: CGEvent) -> PhysicalCleaningEventKind {
        switch type {
        case .keyDown:
            let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            return .keyDown(keyCode: keyCode, isAutoRepeat: isRepeat)
        case .keyUp:
            let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            return .keyUp(keyCode: keyCode)
        case .flagsChanged:
            return .flagsChanged
        case .leftMouseDown, .leftMouseUp,
             .rightMouseDown, .rightMouseUp,
             .otherMouseDown, .otherMouseUp,
             .mouseMoved,
             .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
             .scrollWheel:
            return .pointer
        default:
            if type.rawValue == 14 {
                return .systemDefined
            }
            if [18, 19, 20, 29, 30, 31, 32, 34].contains(type.rawValue) {
                return .pointer
            }
            return .other
        }
    }
}
