import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Runs all CGEvent measurements exclusively inside `TestWindowController`'s window.
@MainActor
final class InputBenchmark {
    struct Results {
        let click: ClickMeasurement
        let typing: TypingMeasurement
        let selectAll: SelectAllMeasurement
        let eventTag: EventTagMeasurement
        let killSwitch: KillSwitchMeasurement
        let totalInjectedDurationMs: Double
    }

    private let windowController: TestWindowController
    private let monitor: EventTapMonitor
    private let eventSource: CGEventSource?
    private let startedAtNanos: UInt64

    init(windowController: TestWindowController, monitor: EventTapMonitor) {
        self.windowController = windowController
        self.monitor = monitor
        self.eventSource = CGEventSource(stateID: .privateState)
        self.startedAtNanos = MonotonicClock.nowNanos()
    }

    func runAll() throws -> Results {
        monitor.resetCounters()
        var agentPosted = 0

        let click = try measureClick(trials: 5, agentPosted: &agentPosted)
        let typing = try measureUnicodeTyping(trials: 3, agentPosted: &agentPosted)
        let selectAll = try measureCommandA(trials: 3, agentPosted: &agentPosted)

        // Snapshot agent event counts before injecting untagged Escape events for tag + kill-switch tests.
        let postAgentSnapshot = monitor.snapshot()
        let agentSeenTaggedBeforeUntagged = postAgentSnapshot.taggedCount

        let (killSwitch, untaggedSyntheticPosted, untaggedSyntheticSeenUntagged) =
            try measureKillSwitchAndUntaggedEvents()

        let finalSnapshot = monitor.snapshot()
        let misclassified = max(0, agentPosted - agentSeenTaggedBeforeUntagged)
            + max(0, untaggedSyntheticPosted - untaggedSyntheticSeenUntagged)

        let tagResult = EventTagMeasurement(
            tagValueHex: String(format: "0x%016llX", HandsSpikeConfig.agentEventTag),
            tapActive: monitor.isRunning,
            agentEventsPosted: agentPosted,
            agentEventsSeenTagged: agentSeenTaggedBeforeUntagged,
            untaggedSyntheticPosted: untaggedSyntheticPosted,
            untaggedSyntheticSeenUntagged: untaggedSyntheticSeenUntagged,
            misclassifiedCount: misclassified,
            distinguishedCleanly: monitor.isRunning
                && agentSeenTaggedBeforeUntagged > 0
                && untaggedSyntheticSeenUntagged >= untaggedSyntheticPosted
                && finalSnapshot.killSwitchFiredCount == 1
        )

        let totalMs = MonotonicClock.elapsedMillis(from: startedAtNanos, to: MonotonicClock.nowNanos())
        return Results(
            click: click,
            typing: typing,
            selectAll: selectAll,
            eventTag: tagResult,
            killSwitch: killSwitch,
            totalInjectedDurationMs: totalMs
        )
    }

    // MARK: - Move + Click

    private func measureClick(trials: Int, agentPosted: inout Int) throws -> ClickMeasurement {
        let buttonCenter = try windowController.cgCenter(of: windowController.testButton)
        let winCG = try windowController.windowBoundsInCG()
        let parkPoint = CGPoint(x: winCG.minX + 36, y: winCG.minY + 60)

        var moveToActionSamples: [Double] = []
        var downToActionSamples: [Double] = []
        var upToActionSamples: [Double] = []
        var tapDownToActionSamples: [Double] = []
        var tapUpToActionSamples: [Double] = []

        for _ in 0..<trials {
            windowController.resetClickState()

            // Move away first so each trial includes a real move into the button.
            try postMouseEvent(type: .mouseMoved, at: parkPoint, tagged: true)
            agentPosted += 1
            windowController.pumpRunLoop(timeoutSeconds: 0.02) { false }

            let movePostNanos = MonotonicClock.nowNanos()
            try postMouseEvent(type: .mouseMoved, at: buttonCenter, tagged: true)
            agentPosted += 1

            let downPostNanos = MonotonicClock.nowNanos()
            try postMouseEvent(type: .leftMouseDown, at: buttonCenter, tagged: true)
            agentPosted += 1

            windowController.pumpRunLoop(timeoutSeconds: 0.008) { false }

            let upPostNanos = MonotonicClock.nowNanos()
            try postMouseEvent(type: .leftMouseUp, at: buttonCenter, tagged: true)
            agentPosted += 1

            let clicked = windowController.pumpRunLoop(timeoutSeconds: 1.0) {
                self.windowController.clickCount > 0
            }
            if clicked, let actionNanos = windowController.lastClickNanos {
                moveToActionSamples.append(MonotonicClock.elapsedMillis(from: movePostNanos, to: actionNanos))
                downToActionSamples.append(MonotonicClock.elapsedMillis(from: downPostNanos, to: actionNanos))
                upToActionSamples.append(MonotonicClock.elapsedMillis(from: upPostNanos, to: actionNanos))

                let snap = monitor.snapshot()
                if let tapDown = snap.lastLeftMouseDownNanos, actionNanos >= tapDown {
                    tapDownToActionSamples.append(MonotonicClock.elapsedMillis(from: tapDown, to: actionNanos))
                }
                if let tapUp = snap.lastLeftMouseUpNanos, actionNanos >= tapUp {
                    tapUpToActionSamples.append(MonotonicClock.elapsedMillis(from: tapUp, to: actionNanos))
                }
            }
            windowController.pumpRunLoop(timeoutSeconds: 0.03) { false }
        }

        return ClickMeasurement(
            trials: trials,
            targetButtonCGX: buttonCenter.x,
            targetButtonCGY: buttonCenter.y,
            moveToActionMs: LatencyStats(samplesMs: moveToActionSamples),
            mouseDownToActionMs: LatencyStats(samplesMs: downToActionSamples),
            mouseUpToActionMs: LatencyStats(samplesMs: upToActionSamples),
            tapSawDownToActionMs: tapDownToActionSamples.isEmpty ? nil : LatencyStats(samplesMs: tapDownToActionSamples),
            tapSawUpToActionMs: tapUpToActionSamples.isEmpty ? nil : LatencyStats(samplesMs: tapUpToActionSamples)
        )
    }

    // MARK: - Unicode Typing

    private func measureUnicodeTyping(trials: Int, agentPosted: inout Int) throws -> TypingMeasurement {
        let fieldCenter = try windowController.cgCenter(of: windowController.textField)
        let sample = HandsSpikeConfig.unicodeSample
        var results: [TypingTrial] = []

        for _ in 0..<trials {
            // Click the text field to focus it natively.
            try postMouseEvent(type: .mouseMoved, at: fieldCenter, tagged: true)
            agentPosted += 1
            try postMouseEvent(type: .leftMouseDown, at: fieldCenter, tagged: true)
            agentPosted += 1
            try postMouseEvent(type: .leftMouseUp, at: fieldCenter, tagged: true)
            agentPosted += 1
            windowController.pumpRunLoop(timeoutSeconds: 0.05) {
                self.windowController.textField.currentEditor() != nil
            }

            windowController.resetTextState()
            windowController.window.makeFirstResponder(windowController.textField)
            windowController.pumpRunLoop(timeoutSeconds: 0.03) { false }

            let startNanos = MonotonicClock.nowNanos()
            for char in sample {
                let utf16 = Array(String(char).utf16)
                try postUnicodeKey(utf16: utf16, keyDown: true, tagged: true)
                agentPosted += 1
                try postUnicodeKey(utf16: utf16, keyDown: false, tagged: true)
                agentPosted += 1
            }

            let settled = windowController.pumpRunLoop(timeoutSeconds: 1.5) {
                self.windowController.textField.stringValue.count >= sample.count
            }
            let endNanos = windowController.lastTextChangeNanos ?? MonotonicClock.nowNanos()
            let actual = windowController.textField.stringValue
            let durationMs = MonotonicClock.elapsedMillis(from: startNanos, to: endNanos)
            let charsPerSec = durationMs > 0 ? (Double(actual.count) / (durationMs / 1000.0)) : 0
            let exact = settled && (actual == sample)
            let utf8Match = Array(actual.utf8) == Array(sample.utf8)
            let diff: String? = exact ? nil : "expected='\(sample)' actual='\(actual)'"

            results.append(TypingTrial(
                expected: sample,
                actual: actual,
                exactMatch: exact,
                utf8Match: utf8Match,
                characterCount: sample.count,
                utf16Count: sample.utf16.count,
                durationMs: durationMs,
                charsPerSecond: charsPerSec,
                missingAccentsOrDiff: diff
            ))
            windowController.pumpRunLoop(timeoutSeconds: 0.03) { false }
        }

        let cpsStats = LatencyStats(samplesMs: results.map(\.charsPerSecond))
        let durStats = LatencyStats(samplesMs: results.map(\.durationMs))
        return TypingMeasurement(
            sample: sample,
            trials: results,
            allExactMatch: results.allSatisfy(\.exactMatch),
            medianCharsPerSecond: cpsStats.medianMs,
            medianDurationMs: durStats.medianMs
        )
    }

    // MARK: - Cmd+A

    private func measureCommandA(trials: Int, agentPosted: inout Int) throws -> SelectAllMeasurement {
        let sample = HandsSpikeConfig.unicodeSample
        let expectedLen = (sample as NSString).length
        var samplesMs: [Double] = []
        var successes = 0
        var lastLen = 0

        for _ in 0..<trials {
            windowController.textField.stringValue = sample
            windowController.window.makeFirstResponder(windowController.textField)
            windowController.pumpRunLoop(timeoutSeconds: 0.05) {
                self.windowController.textField.currentEditor() != nil
            }
            if let editor = windowController.textField.currentEditor() {
                editor.selectedRange = NSRange(location: expectedLen, length: 0)
            }
            windowController.pumpRunLoop(timeoutSeconds: 0.02) { false }

            let postNanos = MonotonicClock.nowNanos()
            try postKeyCode(CGKeyCode(kVK_ANSI_A), flags: .maskCommand, keyDown: true, tagged: true)
            agentPosted += 1
            try postKeyCode(CGKeyCode(kVK_ANSI_A), flags: .maskCommand, keyDown: false, tagged: true)
            agentPosted += 1

            var selectedAt: UInt64?
            let ok = windowController.pumpRunLoop(timeoutSeconds: 1.0) {
                if let editor = self.windowController.textField.currentEditor(),
                   editor.selectedRange == NSRange(location: 0, length: expectedLen) {
                    selectedAt = MonotonicClock.nowNanos()
                    return true
                }
                return false
            }
            lastLen = windowController.textField.currentEditor()?.selectedRange.length ?? 0
            if ok, let done = selectedAt {
                successes += 1
                samplesMs.append(MonotonicClock.elapsedMillis(from: postNanos, to: done))
            }
        }

        return SelectAllMeasurement(
            trials: trials,
            successCount: successes,
            postToSelectedMs: LatencyStats(samplesMs: samplesMs),
            expectedLength: expectedLen,
            lastSelectedLength: lastLen
        )
    }

    // MARK: - Kill Switch & Untagged Verification

    private func measureKillSwitchAndUntaggedEvents() throws -> (KillSwitchMeasurement, Int, Int) {
        // Keep focus safely on our window before sending any Escape events.
        windowController.window.makeFirstResponder(windowController.textField)
        monitor.resetCounters()

        // 1. Negative check: 2 TAGGED Escape events within 100 ms must NOT trigger kill switch.
        try postKeyCode(CGKeyCode(kVK_Escape), flags: [], keyDown: true, tagged: true)
        try postKeyCode(CGKeyCode(kVK_Escape), flags: [], keyDown: false, tagged: true)
        windowController.pumpRunLoop(timeoutSeconds: 0.08) { false }
        try postKeyCode(CGKeyCode(kVK_Escape), flags: [], keyDown: true, tagged: true)
        try postKeyCode(CGKeyCode(kVK_Escape), flags: [], keyDown: false, tagged: true)
        windowController.pumpRunLoop(timeoutSeconds: 0.08) { false }
        let taggedIgnored = (monitor.snapshot().killSwitchFiredCount == 0)

        // 2. Negative check: 2 untagged Escape events separated by > 1.0 s (1.15 s) must NOT trigger.
        monitor.resetCounters()
        let beforeUntagged = monitor.snapshot().untaggedCount
        var untaggedPosted = 0

        try postKeyCode(CGKeyCode(kVK_Escape), flags: [], keyDown: true, tagged: false)
        untaggedPosted += 1
        try postKeyCode(CGKeyCode(kVK_Escape), flags: [], keyDown: false, tagged: false)
        untaggedPosted += 1
        windowController.pumpRunLoop(timeoutSeconds: 1.15) { false }
        try postKeyCode(CGKeyCode(kVK_Escape), flags: [], keyDown: true, tagged: false)
        untaggedPosted += 1
        try postKeyCode(CGKeyCode(kVK_Escape), flags: [], keyDown: false, tagged: false)
        untaggedPosted += 1
        windowController.pumpRunLoop(timeoutSeconds: 0.1) { false }
        let slowIgnored = (monitor.snapshot().killSwitchFiredCount == 0)

        // 3. Positive check: 2 untagged Escape events ~200 ms apart MUST trigger kill switch.
        let targetGapMs = 200.0
        let firstUntagged = monitor.snapshot().killSwitchFiredCount
        monitor.detector.reset()

        let firstEscPost = MonotonicClock.nowNanos()
        try postKeyCode(CGKeyCode(kVK_Escape), flags: [], keyDown: true, tagged: false)
        untaggedPosted += 1
        try postKeyCode(CGKeyCode(kVK_Escape), flags: [], keyDown: false, tagged: false)
        untaggedPosted += 1
        windowController.pumpRunLoop(timeoutSeconds: targetGapMs / 1000.0) { false }

        let secondEscPost = MonotonicClock.nowNanos()
        try postKeyCode(CGKeyCode(kVK_Escape), flags: [], keyDown: true, tagged: false)
        untaggedPosted += 1
        try postKeyCode(CGKeyCode(kVK_Escape), flags: [], keyDown: false, tagged: false)
        untaggedPosted += 1

        let triggered = windowController.pumpRunLoop(timeoutSeconds: 0.5) {
            self.monitor.snapshot().killSwitchFiredCount > firstUntagged
        }
        let snap = monitor.snapshot()
        let untaggedSeen = snap.untaggedCount - beforeUntagged

        let postToCallbackMs = snap.lastKillSwitchCallbackNanos.map {
            MonotonicClock.elapsedMillis(from: secondEscPost, to: $0)
        }
        let tapToCallbackMs: Double? = {
            guard let rx = snap.lastKillSwitchTapReceiveNanos,
                  let cb = snap.lastKillSwitchCallbackNanos else { return nil }
            return MonotonicClock.elapsedMillis(from: rx, to: cb)
        }()
        let actualGapMs = snap.lastKillSwitchGapNanos.map { Double($0) / 1_000_000.0 }
            ?? MonotonicClock.elapsedMillis(from: firstEscPost, to: secondEscPost)

        let measurement = KillSwitchMeasurement(
            windowMs: Double(HandsSpikeConfig.killSwitchWindowNanos) / 1_000_000.0,
            taggedDoubleEscIgnored: taggedIgnored,
            slowUntaggedDoubleEscIgnored: slowIgnored,
            fastUntaggedDoubleEscTriggered: triggered,
            postSecondEscToCallbackMs: postToCallbackMs,
            tapReceiveToCallbackMs: tapToCallbackMs,
            interTapGapMs: actualGapMs
        )
        return (measurement, untaggedPosted, untaggedSeen)
    }

    // MARK: - Low-level Event Posting (guarded)

    private func postMouseEvent(type: CGEventType, at point: CGPoint, tagged: Bool) throws {
        try windowController.assertFrontmostAndKey(startedAtNanos: startedAtNanos)
        guard let event = CGEvent(
            mouseEventSource: eventSource,
            mouseType: type,
            mouseCursorPosition: point,
            mouseButton: .left
        ) else {
            return
        }
        if tagged {
            event.setIntegerValueField(.eventSourceUserData, value: HandsSpikeConfig.agentEventTag)
        } else {
            event.setIntegerValueField(.eventSourceUserData, value: 0)
        }
        event.post(tap: .cghidEventTap)
    }

    private func postUnicodeKey(utf16: [UniChar], keyDown: Bool, tagged: Bool) throws {
        try windowController.assertFrontmostAndKey(startedAtNanos: startedAtNanos)
        guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: keyDown) else {
            return
        }
        event.flags = []
        utf16.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress {
                event.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
            }
        }
        if tagged {
            event.setIntegerValueField(.eventSourceUserData, value: HandsSpikeConfig.agentEventTag)
        } else {
            event.setIntegerValueField(.eventSourceUserData, value: 0)
        }
        event.post(tap: .cghidEventTap)
    }

    private func postKeyCode(_ keyCode: CGKeyCode, flags: CGEventFlags, keyDown: Bool, tagged: Bool) throws {
        try windowController.assertFrontmostAndKey(startedAtNanos: startedAtNanos)
        guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: keyDown) else {
            return
        }
        event.flags = flags
        if tagged {
            event.setIntegerValueField(.eventSourceUserData, value: HandsSpikeConfig.agentEventTag)
        } else {
            event.setIntegerValueField(.eventSourceUserData, value: 0)
        }
        event.post(tap: .cghidEventTap)
    }
}
