import SwiftUI
import XCTest
@testable import XrayKeeperTunnel

final class StrokeIconTests: XCTestCase {
    func testPowerStemAndRingAreSeparate() {
        var starts: [CGPoint] = []
        var lines = 0
        StrokeIcon.power.path(in: CGRect(x: 0, y: 0, width: 24, height: 24)).forEach { element in
            switch element {
            case .move(let point): starts.append(point)
            case .line(let end):
                lines += 1
                // Only the vertical stem is a line; the arc adds at most a zero-length one.
                if let start = starts.last { XCTAssertEqual(start.x, end.x, accuracy: 0.01) }
            default: break
            }
        }
        XCTAssertEqual(starts.count, 2)
        XCTAssertGreaterThanOrEqual(lines, 1)
    }
}
