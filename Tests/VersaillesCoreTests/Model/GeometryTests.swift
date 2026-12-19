import Foundation
import Testing
@testable import VersaillesCore

@Test func rectDerivedValuesContainsAndIntersection() {
    let rect = Rect(x: 10, y: 20, width: 100, height: 50)

    #expect(rect.center == Point(x: 60, y: 45))
    #expect(rect.minX == 10)
    #expect(rect.maxX == 110)
    #expect(rect.minY == 20)
    #expect(rect.maxY == 70)
    #expect(rect.contains(Point(x: 10, y: 20)))
    #expect(rect.contains(Point(x: 110, y: 70)))
    #expect(!rect.contains(Point(x: 111, y: 70)))

    let overlap = rect.intersection(Rect(x: 50, y: 40, width: 100, height: 100))
    #expect(overlap == Rect(x: 50, y: 40, width: 60, height: 30))
    #expect(rect.intersection(Rect(x: 200, y: 200, width: 10, height: 10)) == nil)
}
