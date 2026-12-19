import AppKit
import SwiftUI

/// Only this mouse path can respond to a prompt. There is no target/action or AXPress fallback.
struct ConfirmationClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> ClickView { ClickView() }

    func updateNSView(_ view: ClickView, context: Context) {
        view.action = action
    }

    final class ClickView: NSView {
        fileprivate var action: (() -> Void)?
        private var pressed = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            pressed = accepts(event, type: .leftMouseDown)
        }

        override func mouseDragged(with event: NSEvent) {
            if !accepts(event, type: .leftMouseDragged) { pressed = false }
        }

        override func mouseUp(with event: NSEvent) {
            let wasPressed = pressed
            pressed = false
            guard wasPressed, accepts(event, type: .leftMouseUp) else { return }
            action?()
        }

        private func accepts(_ event: NSEvent, type: NSEvent.EventType) -> Bool {
            guard let window, window.isVisible, event.window === window, event.type == type,
                  let source = event.cgEvent, ConfirmationClick.isUserInput(source) else { return false }
            let radius = bounds.height / 2
            return NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
                .contains(convert(event.locationInWindow, from: nil))
        }
    }

    static func isUserInput(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.eventSourceUserData) != CGInputMapping.defaultAgentEventTag
            && event.getIntegerValueField(.eventSourceStateID) == Int64(CGEventSourceStateID.hidSystemState.rawValue)
            && event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid())
    }
}
