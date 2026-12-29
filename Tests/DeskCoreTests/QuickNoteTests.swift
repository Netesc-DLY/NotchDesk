import XCTest
import CoreGraphics
import os
#if SWIFT_PACKAGE
import DeskCore
#endif
@testable import NotchDesk

final class QuickNoteTests: XCTestCase {
    private let desk = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let preview = CGRect(x: 1258, y: 728, width: 254, height: 254)
    private let point = CGPoint(x: 1511, y: 981)

    func testNativePreviewGeometryRejectsOrdinaryNoteAndSecondaryPanel() {
        XCTAssertTrue(QuickNoteCheck.matches(preview, at: .bottomRight, in: desk))
        XCTAssertFalse(QuickNoteCheck.matches(preview, at: .bottomLeft, in: desk))
        XCTAssertFalse(QuickNoteCheck.matches(desk, at: .bottomRight, in: desk))
        XCTAssertFalse(QuickNoteCheck.matches(preview.offsetBy(dx: 1512, dy: -982), at: .bottomRight, in: desk))
        XCTAssertFalse(QuickNoteCheck.matches(preview.offsetBy(dx: -120, dy: -90), at: .bottomRight, in: desk))
        for corner in DesktopCorner.allCases {
            let frame = CGRect(x: corner.right ? desk.maxX - 254 : 0,
                               y: corner.bottom ? desk.maxY - 254 : 0, width: 254, height: 254)
            XCTAssertTrue(QuickNoteCheck.matches(frame, at: corner, in: desk))
        }
    }

    @MainActor func testPrivatePointerSampleOnlyChecksConfiguredCornerAndStopsAfterConfirmation() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let configuration = CornerLayout(actions: [.topLeft: 2, .bottomLeft: 4, .bottomRight: 14])
        let check = QuickNoteCheck(desktop: desk, preferences: configuration) { [preview] corner, bounds in
            calls.withLock { $0 += 1 }
            return QuickNoteCheck.matches(preview, at: corner, in: bounds)
        }
        for point in [CGPoint.zero, .init(x: 1511, y: 0), .init(x: 1512, y: 982), .init(x: 1505, y: 978)] {
            check.sample(point)
        }
        XCTAssertNil(check.result)
        XCTAssertEqual(calls.withLock { $0 }, 0)
        var mouse = PointerBoundary(rect: desk, initial: .zero)
        for delta in (0...120).reversed() {
            let location = CGPoint(x: 1511 - delta, y: 981 - delta)
            XCTAssertEqual(mouse.handle(.move, at: location, button: 0), .pass)
            check.sample(mouse.lastValid)
        }
        for _ in 0..<50 {
            if check.result != nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(check.result, .seen(.bottomRight))
        for _ in 0..<40 { check.sample(point) }
        XCTAssertEqual(calls.withLock { $0 }, 1)
        XCTAssertEqual(mouse.handle(.down, at: point, button: 0), .pass)
        XCTAssertEqual(mouse.handle(.up, at: point, button: 0), .pass)
    }

    @MainActor func testUnconfirmedPreviewIsBoundedPerHoverAndCanBeRetried() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let check = QuickNoteCheck(desktop: desk, preferences: CornerLayout(actions: [.bottomRight: 14])) { _, _ in
            calls.withLock { $0 += 1; return $0 == 4 }
        }
        for _ in 0..<30 {
            check.sample(point)
            if check.result != nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(check.result, .unknown(.bottomRight))
        for _ in 0..<40 { check.sample(point) }
        XCTAssertEqual(calls.withLock { $0 }, 3)
        check.sample(nil)
        check.sample(point)
        for _ in 0..<50 {
            if check.result == .seen(.bottomRight) { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(check.result, .seen(.bottomRight))
        XCTAssertEqual(calls.withLock { $0 }, 4)
    }

    @MainActor func testLeavingOrStoppingIgnoresLateMetadata() async throws {
        let check = QuickNoteCheck(desktop: desk, preferences: CornerLayout(actions: [.bottomRight: 14])) { _, _ in
            try? await Task.sleep(for: .milliseconds(20))
            return true
        }
        check.sample(point)
        check.sample(nil)
        try await Task.sleep(for: .milliseconds(45))
        XCTAssertNil(check.result)
    }

    @MainActor func testImplicitDefaultBottomRightQuickNoteIsMonitored() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        // Dock plist 未显式写入右下角时，系统默认为快速备忘录。
        let check = QuickNoteCheck(desktop: desk, preferences: CornerLayout(actions: [:])) { [preview] corner, bounds in
            calls.withLock { $0 += 1 }
            return corner == .bottomRight && QuickNoteCheck.matches(preview, at: corner, in: bounds)
        }
        check.sample(point)
        for _ in 0..<50 {
            if check.result != nil { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(check.result, .seen(.bottomRight))
        XCTAssertEqual(calls.withLock { $0 }, 1)
    }
}
