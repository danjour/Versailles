import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Read-only accessibility benchmark. It never performs AX actions and never persists element text.
enum AccessibilityBenchmark {
    private static let fullTreeMaxElements = 10_000
    private static let fullTreeMaxDepth = 48
    private static let prunedTreeMaxElements = 50
    private static let prunedTreeMaxDepth = 32
    private static let treeIterations = 5
    private static let hitTestIterations = 50

    typealias ApplicationInfo = AccessibilityBenchmarkReport.ApplicationInfo
    typealias TreeModeResult = AccessibilityBenchmarkReport.TreeModeResult
    typealias HitTestResult = AccessibilityBenchmarkReport.HitTestResult

    static func run() async -> AccessibilityBenchmarkReport {
        guard let frontmost = await frontmostApplication() else {
            return AccessibilityBenchmarkReport(
                application: nil,
                applicationSource: "unavailable",
                fullTree: nil,
                prunedInteractiveTree: nil,
                hitTest: nil,
                error: "Could not determine the frontmost application through NSWorkspace or the system-wide AX focused application."
            )
        }

        let appElement = AXUIElementCreateApplication(frontmost.info.pid)
        let fullTree = measureTree(
            root: appElement,
            interactiveOnly: false,
            maxElements: fullTreeMaxElements,
            maxDepth: fullTreeMaxDepth,
            iterations: treeIterations
        )
        let prunedTree = measureTree(
            root: appElement,
            interactiveOnly: true,
            maxElements: prunedTreeMaxElements,
            maxDepth: prunedTreeMaxDepth,
            iterations: treeIterations
        )
        let hitTest = measureHitTest(appElement: appElement)

        return AccessibilityBenchmarkReport(
            application: frontmost.info,
            applicationSource: frontmost.source,
            fullTree: fullTree,
            prunedInteractiveTree: prunedTree,
            hitTest: hitTest,
            error: nil
        )
    }

    private static func frontmostApplication() async -> (info: ApplicationInfo, source: String)? {
        let workspaceInfo = await MainActor.run { () -> ApplicationInfo? in
            guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
            return ApplicationInfo(
                pid: app.processIdentifier,
                name: app.localizedName,
                bundleIdentifier: app.bundleIdentifier
            )
        }
        if let workspaceInfo {
            return (workspaceInfo, "NSWorkspace.frontmostApplication")
        }

        let systemWide = AXUIElementCreateSystemWide()
        guard let focusedApplication = axElementAttribute(systemWide, kAXFocusedApplicationAttribute) else {
            return nil
        }
        var pid = pid_t(0)
        guard AXUIElementGetPid(focusedApplication, &pid) == .success else {
            return nil
        }
        let runningApp = NSRunningApplication(processIdentifier: pid)
        return (
            ApplicationInfo(
                pid: pid,
                name: runningApp?.localizedName,
                bundleIdentifier: runningApp?.bundleIdentifier
            ),
            "AXFocusedApplication"
        )
    }

    private static func measureTree(
        root: AXUIElement,
        interactiveOnly: Bool,
        maxElements: Int,
        maxDepth: Int,
        iterations: Int
    ) -> TreeModeResult {
        var durations: [Double] = []
        var includedCounts: [Int] = []
        var scannedCounts: [Int] = []
        var interactiveCounts: [Int] = []
        var actionableCounts: [Int] = []
        var maxDepthObserved = 0
        var truncationReasons = Set<String>()

        for _ in 0..<iterations {
            let start = MonotonicClock.nowNanos()
            let summary = collectTree(
                root: root,
                interactiveOnly: interactiveOnly,
                maxElements: maxElements,
                maxDepth: maxDepth
            )
            let end = MonotonicClock.nowNanos()
            durations.append(MonotonicClock.elapsedMillis(from: start, to: end))
            includedCounts.append(summary.includedCount)
            scannedCounts.append(summary.scannedCount)
            interactiveCounts.append(summary.interactiveCount)
            actionableCounts.append(summary.actionableCount)
            maxDepthObserved = max(maxDepthObserved, summary.maxDepth)
            truncationReasons.formUnion(summary.truncationReasons)
        }

        return TreeModeResult(
            iterations: iterations,
            elementCountMedian: median(of: includedCounts.map(Double.init)),
            elementCountMin: includedCounts.min() ?? 0,
            elementCountMax: includedCounts.max() ?? 0,
            scannedNodeCountMedian: median(of: scannedCounts.map(Double.init)),
            maxDepthObserved: maxDepthObserved,
            interactiveElementCountMedian: median(of: interactiveCounts.map(Double.init)),
            actionableElementCountMedian: median(of: actionableCounts.map(Double.init)),
            truncated: !truncationReasons.isEmpty,
            truncationReasons: truncationReasons.sorted(),
            timeMs: LatencyStats(samplesMs: durations)
        )
    }

    private struct TraversalSummary {
        var includedCount = 0
        var scannedCount = 0
        var interactiveCount = 0
        var actionableCount = 0
        var maxDepth = 0
        var truncationReasons = Set<String>()
    }

    private struct QueueItem {
        let element: AXUIElement
        let depth: Int
    }

    private static func collectTree(
        root: AXUIElement,
        interactiveOnly: Bool,
        maxElements: Int,
        maxDepth: Int
    ) -> TraversalSummary {
        var summary = TraversalSummary()
        var queue = [QueueItem(element: root, depth: 0)]
        var index = 0

        while index < queue.count {
            let item = queue[index]
            index += 1
            summary.scannedCount += 1
            summary.maxDepth = max(summary.maxDepth, item.depth)

            let role = stringAttribute(item.element, kAXRoleAttribute)
            let actions = actionNames(item.element)
            let isInteractive = isInteractiveRole(role) || isActionable(actions)
            if isInteractive {
                summary.interactiveCount += 1
            }
            if !actions.isEmpty {
                summary.actionableCount += 1
            }

            let shouldInclude = !interactiveOnly || isInteractive
            if shouldInclude {
                if summary.includedCount < maxElements {
                    summary.includedCount += 1
                } else {
                    summary.truncationReasons.insert("maxElements \(maxElements) reached")
                }
            }

            if interactiveOnly && summary.includedCount >= maxElements {
                summary.truncationReasons.insert("snapshot capped at \(maxElements) interactive elements")
                break
            }
            if !interactiveOnly && summary.includedCount >= maxElements {
                summary.truncationReasons.insert("safety cap of \(maxElements) total elements reached")
                break
            }
            if item.depth >= maxDepth {
                summary.truncationReasons.insert("maxDepth \(maxDepth) reached")
                continue
            }

            for child in childElements(of: item.element) {
                queue.append(QueueItem(element: child, depth: item.depth + 1))
            }
        }

        return summary
    }

    private static func measureHitTest(appElement: AXUIElement) -> HitTestResult? {
        guard let point = preferredHitPoint(appElement: appElement) else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var durations: [Double] = []
        var successCount = 0
        var lastRole: String?

        for _ in 0..<hitTestIterations {
            var hit: AXUIElement?
            let start = MonotonicClock.nowNanos()
            let error = AXUIElementCopyElementAtPosition(
                systemWide,
                Float(point.x),
                Float(point.y),
                &hit
            )
            let end = MonotonicClock.nowNanos()
            durations.append(MonotonicClock.elapsedMillis(from: start, to: end))
            if error == .success, let hit {
                successCount += 1
                lastRole = stringAttribute(hit, kAXRoleAttribute)
            }
        }

        return HitTestResult(
            iterations: hitTestIterations,
            successCount: successCount,
            testedX: point.x,
            testedY: point.y,
            timeMs: LatencyStats(samplesMs: durations),
            lastElementRole: lastRole
        )
    }

    private static func preferredHitPoint(appElement: AXUIElement) -> CGPoint? {
        if let focusedWindow = axElementAttribute(appElement, kAXFocusedWindowAttribute),
           let frame = frame(of: focusedWindow) {
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        if let firstWindow = (arrayAttribute(appElement, kAXWindowsAttribute) as [AXUIElement]).first,
           let frame = frame(of: firstWindow) {
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        let bounds = CGDisplayBounds(CGMainDisplayID())
        guard !bounds.isNull && !bounds.isEmpty else { return nil }
        return CGPoint(x: bounds.midX, y: bounds.midY)
    }

    private static func copyAttribute(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success else { return nil }
        return value
    }

    private static func axElementAttribute(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copyAttribute(element, attribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    private static func arrayAttribute(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        copyAttribute(element, attribute) as? [AXUIElement] ?? []
    }

    private static func childElements(of element: AXUIElement) -> [AXUIElement] {
        let children = arrayAttribute(element, kAXChildrenAttribute)
        if !children.isEmpty { return children }
        let visibleChildren = arrayAttribute(element, kAXVisibleChildrenAttribute)
        if !visibleChildren.isEmpty { return visibleChildren }
        return arrayAttribute(element, kAXWindowsAttribute)
    }

    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        copyAttribute(element, attribute) as? String
    }

    private static func actionNames(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let positionValue = copyAttribute(element, kAXPositionAttribute),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              let sizeValue = copyAttribute(element, kAXSizeAttribute),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else {
            return nil
        }
        let axPosition = (positionValue as! AXValue)
        let axSize = (sizeValue as! AXValue)
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(axPosition, .cgPoint, &point),
              AXValueGetValue(axSize, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    private static func isInteractiveRole(_ role: String?) -> Bool {
        guard let role else { return false }
        let interactiveRoles: Set<String> = [
            kAXButtonRole,
            "AXLink",
            kAXTextFieldRole,
            kAXTextAreaRole,
            kAXCheckBoxRole,
            kAXRadioButtonRole,
            kAXMenuItemRole,
            kAXMenuRole,
            kAXMenuBarRole,
            "AXTab",
            kAXPopUpButtonRole,
            kAXComboBoxRole,
            kAXSliderRole,
            kAXIncrementorRole,
            kAXValueIndicatorRole,
            kAXScrollBarRole,
        ]
        return interactiveRoles.contains(role)
    }

    private static func isActionable(_ actions: [String]) -> Bool {
        let actionSet = Set(actions)
        let meaningfulActions: Set<String> = [
            kAXPressAction,
            kAXIncrementAction,
            kAXDecrementAction,
            kAXConfirmAction,
            kAXPickAction,
            kAXRaiseAction,
            kAXShowMenuAction,
            "AXScrollToVisible",
        ]
        return !actionSet.isDisjoint(with: meaningfulActions)
    }

    private static func median(of values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        if sorted.count % 2 == 1 { return sorted[sorted.count / 2] }
        return (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }
}
