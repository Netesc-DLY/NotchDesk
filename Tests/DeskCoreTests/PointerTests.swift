import CoreGraphics
import XCTest
#if SWIFT_PACKAGE
import DeskCore
#else
@testable import NotchDesk
#endif

final class PointerTests: XCTestCase {
    let center = CGPoint(x: 756, y: 491)
    let edge = CGPoint(x: 1511, y: 0)
    let outside = CGPoint(x: 1530, y: -42)
    let desk = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func testNativeTopEdgeAndDraggingRelease() {
        var gate = PointerBoundary(rect: desk, initial: center)
        XCTAssertEqual(gate.handle(.move, at: .zero, button: 0), .pass)
        XCTAssertEqual(gate.handle(.down, at: .zero, button: 0), .pass)
        XCTAssertEqual(gate.handle(.drag, at: outside, button: 0), .returnTo(edge, forward: true))
        XCTAssertEqual(gate.handle(.up, at: outside, button: 0), .returnTo(edge, forward: true))
    }

    func testSuppressedClickCannotLeaveUnpairedDragOrUp() {
        var gate = PointerBoundary(rect: desk, initial: center)
        XCTAssertEqual(gate.handle(.down, at: outside, button: 2), .returnTo(center, forward: false))
        XCTAssertEqual(gate.handle(.drag, at: edge, button: 2), .suppress)
        XCTAssertEqual(gate.handle(.down, at: edge, button: 0), .pass)
        XCTAssertEqual(gate.handle(.up, at: edge, button: 0), .pass)
        XCTAssertEqual(gate.handle(.up, at: center, button: 2), .suppress)
        XCTAssertEqual(gate.handle(.down, at: center, button: 2), .pass)
        XCTAssertEqual(gate.handle(.up, at: center, button: 2), .pass)
    }

    func testOutOfBoundsScrollReturnsToLastValidPoint() {
        var gate = PointerBoundary(rect: desk, initial: center)
        XCTAssertEqual(gate.handle(.scroll, at: edge, button: 0), .pass)
        XCTAssertEqual(gate.handle(.scroll, at: outside, button: 0), .returnTo(edge, forward: false))
        XCTAssertEqual(gate.handle(.move, at: outside, button: 0), .returnTo(edge, forward: true))
    }

    func testMissingReleaseDoesNotPoisonNextClick() {
        var gate = PointerBoundary(rect: desk, initial: center)
        _ = gate.handle(.down, at: outside, button: 1)
        XCTAssertEqual(gate.handle(.down, at: center, button: 1), .pass)
        XCTAssertEqual(gate.handle(.up, at: center, button: 1), .pass)
    }
}
