import Foundation
import VersaillesCore

/// The desired screen-capture activity level.
public enum CaptureActivity: String, CaseIterable, Hashable, Codable, Sendable {
    case idle
    case active
}

/// The encoded image format requested from a screen source.
public enum CaptureFormat: Hashable, Codable, Sendable {
    case jpeg(quality: Double)
    case png
}

/// Configuration for one-shot or continuous screen capture.
public struct CaptureConfiguration: Hashable, Codable, Sendable {
    public var display: DisplayID?
    public var maxDimension: Int
    public var format: CaptureFormat
    public var idleFPS: Double
    public var activeFPS: Double
    public var changeThreshold: Double
    public var excludeOwnWindows: Bool
    public var showsCursor: Bool

    public init(
        display: DisplayID? = nil,
        maxDimension: Int,
        format: CaptureFormat,
        idleFPS: Double,
        activeFPS: Double,
        changeThreshold: Double,
        excludeOwnWindows: Bool,
        showsCursor: Bool
    ) {
        self.display = display
        self.maxDimension = maxDimension
        self.format = format
        self.idleFPS = idleFPS
        self.activeFPS = activeFPS
        self.changeThreshold = changeThreshold
        self.excludeOwnWindows = excludeOwnWindows
        self.showsCursor = showsCursor
    }
}

/// A portable source of display information and screen frames.
public protocol ScreenSource: Sendable {
    /// Returns connected displays.
    func displays() async throws -> [DisplayInfo]
    /// Captures one frame.
    func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame
    /// Streams frames when their change ratio passes the configured threshold.
    func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error>
    /// Changes capture activity between low-power idle and active high-frame-rate modes.
    func setActivity(_ level: CaptureActivity) async
}

/// Constraints for an accessibility snapshot query.
public struct AccessibilityQuery: Hashable, Codable, Sendable {
    public var app: AppRef?
    public var maxElements: Int
    public var maxDepth: Int
    public var interactiveOnly: Bool
    public var includeOffscreen: Bool
    public var roles: Set<ElementRole>?

    public init(
        app: AppRef? = nil,
        maxElements: Int,
        maxDepth: Int,
        interactiveOnly: Bool,
        includeOffscreen: Bool,
        roles: Set<ElementRole>? = nil
    ) {
        self.app = app
        self.maxElements = maxElements
        self.maxDepth = maxDepth
        self.interactiveOnly = interactiveOnly
        self.includeOffscreen = includeOffscreen
        self.roles = roles
    }
}

/// A platform accessibility-tree change notification.
public struct AccessibilityChange: Hashable, Codable, Sendable {
    /// The kind of accessibility change.
    public enum Kind: String, CaseIterable, Hashable, Codable, Sendable {
        case treeChanged
        case focusChanged
        case valueChanged
        case windowCreated
        case windowClosed
        case applicationActivated
        case applicationDeactivated
    }

    public var kind: Kind
    public var app: AppRef?
    public var element: ElementID?
    public var at: Date

    public init(kind: Kind, app: AppRef? = nil, element: ElementID? = nil, at: Date) {
        self.kind = kind
        self.app = app
        self.element = element
        self.at = at
    }
}

/// Reads accessibility trees and performs accessibility actions while owning platform element handles.
public protocol AccessibilityReader: Sendable {
    /// Returns the frontmost application, when one exists.
    func frontmostApplication() async throws -> AppRef?
    /// Captures an accessibility snapshot matching a query.
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot
    /// Returns the deepest known element at a global screen point.
    func element(at point: Point) async throws -> ScreenElement?
    /// Performs a named accessibility action on an element.
    func perform(_ actionName: String, on element: ElementID) async throws
    /// Sets the value of an element.
    func setValue(_ value: String, on element: ElementID) async throws
    /// Moves accessibility focus to an element.
    func focus(_ element: ElementID) async throws
    /// Streams accessibility changes, optionally scoped to one application.
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange>
}
