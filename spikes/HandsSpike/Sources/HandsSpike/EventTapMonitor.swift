import CoreGraphics
import Foundation
import os

/// Snapshot of counters and timestamps collected by `EventTapMonitor`.
struct TapCounters: Sendable {
    var taggedCount: Int = 0
    var untaggedCount: Int = 0
    var lastLeftMouseDownNanos: UInt64?
    var lastLeftMouseUpNanos: UInt64?
    var lastTaggedKeyDownNanos: UInt64?
    var lastUntaggedEscapeDownNanos: UInt64?
    var killSwitchFiredCount: Int = 0
    var lastKillSwitchTapReceiveNanos: UInt64?
    var lastKillSwitchCallbackNanos: UInt64?
    var lastKillSwitchGapNanos: UInt64?
    var tapDisabledCount: Int = 0
}

/// Listen-only `CGEventTap` running on a dedicated RunLoop thread.
/// Classifies events by `eventSourceUserData` and feeds untagged Escape events to `KillSwitchDetector`.
final class EventTapMonitor: @unchecked Sendable {
    let detector: KillSwitchDetector

    private let counters = OSAllocatedUnfairLock(initialState: TapCounters())
    private let lifecycle = OSAllocatedUnfairLock<LifecycleState>(initialState: LifecycleState())
    private var retainedSelf: Unmanaged<EventTapMonitor>?

    private struct LifecycleState: @unchecked Sendable {
        var tap: CFMachPort?
        var runLoop: CFRunLoop?
        var source: CFRunLoopSource?
        var exitSemaphore: DispatchSemaphore?
        var running: Bool = false
    }

    private struct RawPointerBox: @unchecked Sendable {
        let pointer: UnsafeMutableRawPointer
    }

    init(detector: KillSwitchDetector = KillSwitchDetector()) {
        self.detector = detector
    }

    deinit {
        stop()
    }

    var isRunning: Bool {
        lifecycle.withLock { $0.running }
    }

    func resetCounters() {
        detector.reset()
        counters.withLock { $0 = TapCounters() }
    }

    func snapshot() -> TapCounters {
        counters.withLock { $0 }
    }

    /// Starts the listen-only tap on a background thread. Returns `false` if TCC blocks tap creation.
    func start(location: CGEventTapLocation = .cgSessionEventTap) -> Bool {
        let alreadyRunning = lifecycle.withLock { $0.running }
        if alreadyRunning { return true }

        let eventsOfInterest: CGEventMask =
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        let ready = DispatchSemaphore(value: 0)
        let exitSem = DispatchSemaphore(value: 0)
        final class StartBox: @unchecked Sendable {
            var started = false
        }
        let box = StartBox()

        let retained = Unmanaged.passRetained(self)
        retainedSelf = retained
        let pointerBox = RawPointerBox(pointer: retained.toOpaque())

        let thread = Thread { [weak self] in
            guard let self else {
                ready.signal()
                exitSem.signal()
                return
            }

            let callback: CGEventTapCallBack = { _, type, event, rawInfo in
                guard let rawInfo else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<EventTapMonitor>.fromOpaque(rawInfo).takeUnretainedValue()
                monitor.handleEvent(type: type, event: event)
                return Unmanaged.passUnretained(event)
            }

            guard let tap = CGEvent.tapCreate(
                tap: location,
                place: .headInsertEventTap,
                options: .listenOnly,
                eventsOfInterest: eventsOfInterest,
                callback: callback,
                userInfo: pointerBox.pointer
            ) else {
                box.started = false
                ready.signal()
                exitSem.signal()
                return
            }

            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            let rl = CFRunLoopGetCurrent()
            if let source {
                CFRunLoopAddSource(rl, source, .commonModes)
            }
            CGEvent.tapEnable(tap: tap, enable: true)

            let nextState = LifecycleState(
                tap: tap,
                runLoop: rl,
                source: source,
                exitSemaphore: exitSem,
                running: true
            )
            self.lifecycle.withLock { state in
                state = nextState
            }

            box.started = true
            ready.signal()

            CFRunLoopRun()

            self.lifecycle.withLock { state in
                if let currentRL = state.runLoop, let src = state.source {
                    CFRunLoopRemoveSource(currentRL, src, .commonModes)
                }
                if let port = state.tap {
                    CGEvent.tapEnable(tap: port, enable: false)
                    CFMachPortInvalidate(port)
                }
                state.tap = nil
                state.source = nil
                state.runLoop = nil
                state.exitSemaphore = nil
                state.running = false
            }
            exitSem.signal()
        }
        thread.name = "com.versailles.hands-spike.event-tap"
        thread.qualityOfService = .userInteractive
        thread.start()

        ready.wait()
        if !box.started {
            exitSem.wait()
            retainedSelf?.release()
            retainedSelf = nil
        }
        return box.started
    }

    private struct UncheckedSendable<T>: @unchecked Sendable {
        let value: T
    }

    func stop() {
        let stopTarget: UncheckedSendable<(CFRunLoop?, DispatchSemaphore?)> = lifecycle.withLock { state in
            guard state.running else { return UncheckedSendable(value: (nil, nil)) }
            state.running = false
            return UncheckedSendable(value: (state.runLoop, state.exitSemaphore))
        }
        if let rl = stopTarget.value.0 {
            CFRunLoopStop(rl)
        }
        stopTarget.value.1?.wait()
        if let retained = retainedSelf {
            retained.release()
            retainedSelf = nil
        }
    }

    private func handleEvent(type: CGEventType, event: CGEvent) {
        let now = MonotonicClock.nowNanos()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let port = lifecycle.withLock { UncheckedSendable(value: $0.tap) }
            if let tap = port.value {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            counters.withLock { $0.tapDisabledCount += 1 }
            return
        }

        let userData = event.getIntegerValueField(.eventSourceUserData)
        let origin = detector.origin(forUserData: userData)
        let keyCode = (type == .keyDown) ? event.getIntegerValueField(.keyboardEventKeycode) : 0
        let isRepeat = (type == .keyDown) ? (event.getIntegerValueField(.keyboardEventAutorepeat) != 0) : false

        counters.withLock { c in
            switch origin {
            case .agent:
                c.taggedCount += 1
            case .user:
                c.untaggedCount += 1
            }

            switch type {
            case .leftMouseDown:
                c.lastLeftMouseDownNanos = now
            case .leftMouseUp:
                c.lastLeftMouseUpNanos = now
            case .keyDown:
                if origin == .agent {
                    c.lastTaggedKeyDownNanos = now
                } else if keyCode == KillSwitchDetector.escapeKeyCode {
                    c.lastUntaggedEscapeDownNanos = now
                }
            default:
                break
            }
        }

        if type == .keyDown {
            if detector.processKeyDown(
                keyCode: keyCode,
                isAutoRepeat: isRepeat,
                userData: userData,
                timestampNanos: now
            ) {
                let callbackNanos = MonotonicClock.nowNanos()
                let gap = detector.snapshot().lastGapNanos
                counters.withLock { c in
                    c.killSwitchFiredCount += 1
                    c.lastKillSwitchTapReceiveNanos = now
                    c.lastKillSwitchCallbackNanos = callbackNanos
                    c.lastKillSwitchGapNanos = gap
                }
            }
        }
    }
}
