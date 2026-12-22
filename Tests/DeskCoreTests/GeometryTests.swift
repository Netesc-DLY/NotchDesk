import XCTest
import CoreGraphics
#if SWIFT_PACKAGE
import DeskCore
#else
@testable import NotchDesk
#endif

final class GeometryTests: XCTestCase {
    private let desk = CGRect(x: 0, y: 0, width: 1512, height: 982)
    private let panel = CGRect(x: 1512, y: 982, width: 1512, height: 982)

    func testRetinaModeSeparatesPointsFromPixels() throws {
        let format = try XCTUnwrap(RetinaSize(points: desk.size, pixels: CGSize(width: 3024, height: 1964)))
        XCTAssertTrue(format.accepts(width: 1512, height: 982, pixelWidth: 3024, pixelHeight: 1964,
                                      refresh: 119.88, requested: 120))
        XCTAssertTrue(format.accepts(width: 1512, height: 982, pixelWidth: 3024, pixelHeight: 1964,
                                      refresh: 59.94, requested: 60))
        XCTAssertFalse(format.accepts(width: 1512, height: 982, pixelWidth: 3024, pixelHeight: 1964,
                                       refresh: 60, requested: 120))
        XCTAssertFalse(format.accepts(width: 3024, height: 1964, pixelWidth: 3024, pixelHeight: 1964,
                                       refresh: 120, requested: 120))
        XCTAssertNil(RetinaSize(points: desk.size, pixels: desk.size))
        XCTAssertNil(RetinaSize(points: .zero, pixels: .zero))
    }

    func testUpperEdgeAndHalfOpenCursorRange() {
        XCTAssertEqual(DesktopGeometry.clamp(CGPoint(x: 31, y: -12), to: desk), CGPoint(x: 31, y: 0))
        XCTAssertEqual(DesktopGeometry.clamp(CGPoint(x: 1512, y: 982), to: desk), CGPoint(x: 1511, y: 981))
        XCTAssertEqual(DesktopGeometry.clamp(.zero, to: desk), .zero)
        XCTAssertTrue(desk.contains(DesktopGeometry.clamp(CGPoint(x: CGFloat.nan, y: 2), to: desk)))
    }

    func testCursorMappingOnScreenOffsets() {
        XCTAssertEqual(DesktopGeometry.map(CGPoint(x: 1521, y: 984), from: panel, to: desk),
                       CGPoint(x: 9, y: 2))
        XCTAssertEqual(DesktopGeometry.map(.zero, from: panel, to: desk), CGPoint(x: 756, y: 491))
        for x in stride(from: -3333, through: 3333, by: 73) {
            for y in stride(from: -3333, through: 3333, by: 87) {
                let clamped = DesktopGeometry.clamp(CGPoint(x: x, y: y), to: panel)
                XCTAssertTrue(panel.contains(clamped))
                XCTAssertEqual(DesktopGeometry.clamp(clamped, to: panel), clamped)
            }
        }
    }

    func testQuartzAppKitConversionWithNonzeroOrigins() {
        XCTAssertEqual(DesktopGeometry.appKitRect(quartz: panel, mainHeight: desk.height),
                       CGRect(x: 1512, y: -982, width: 1512, height: 982))
        let above = CGRect(x: -1260, y: -820, width: 1260, height: 820)
        XCTAssertEqual(DesktopGeometry.appKitRect(quartz: above, mainHeight: desk.height).minY, 982)
        XCTAssertEqual(DesktopGeometry.appKitRect(quartz: desk, mainHeight: 982), desk)
    }

    func testAcceptCornerAndSnappedEdgesRejectOverlapAndWrongMain() {
        XCTAssertTrue(DesktopGeometry.compatible(main: desk, panel: panel, expected: desk.size))
        XCTAssertTrue(DesktopGeometry.compatible(main: desk, panel: desk.offsetBy(dx: 1512, dy: 0),
                                                expected: desk.size))
        XCTAssertFalse(DesktopGeometry.compatible(main: desk, panel: desk.offsetBy(dx: 1511, dy: 0),
                                                 expected: desk.size))
        XCTAssertFalse(DesktopGeometry.compatible(main: panel, panel: desk, expected: desk.size))
    }

    func testOnlyMigrateWindowsOnCoveredPanel() {
        let old = CGRect(x: 1572, y: 992, width: 870, height: 608)
        XCTAssertEqual(DesktopGeometry.migratedOrigin(of: old, panel: panel, desktop: desk),
                       CGPoint(x: 60, y: 10))
        XCTAssertNil(DesktopGeometry.migratedOrigin(of: old.offsetBy(dx: -1512, dy: -982),
                                                    panel: panel, desktop: desk))
        let huge = CGRect(x: 1370, y: 800, width: 1844, height: 1400)
        XCTAssertEqual(DesktopGeometry.migratedOrigin(of: huge, panel: panel, desktop: desk)?.y, 0)
    }

    func testDockInsetIsNotMistakenForMenuBar() {
        let dockOnly = CGRect(x: 0, y: 70, width: 1512, height: 912)
        XCTAssertEqual(DesktopGeometry.reservedTop(frame: desk, visible: dockOnly), 0)
        let withBar = CGRect(x: 0, y: 70, width: 1512, height: 888)
        XCTAssertEqual(DesktopGeometry.reservedTop(frame: desk, visible: withBar), 24)
    }

    func testSimulatedPointerReachesSystemQuickNoteCornerWithoutCrossingScreens() {
        let configuration = CornerLayout(actions: [.topLeft: 2, .bottomLeft: 4, .bottomRight: 14])
        XCTAssertEqual(configuration.preferred, .topRight)
        XCTAssertFalse(configuration.keepsQuickNote(desktop: desk, panel: panel))
        let origins = configuration.candidates(size: desk.size)
        let dest = CGRect(origin: origins[0], size: desk.size)
        XCTAssertEqual(configuration.blockedCorners(desktop: desk, panel: dest), [.topRight])
        XCTAssertEqual(DesktopGeometry.appKitRect(quartz: dest, mainHeight: desk.height),
                       CGRect(x: 1512, y: 982, width: 1512, height: 982))
        for offset in origins {
            let target = CGRect(origin: offset, size: desk.size)
            XCTAssertTrue(configuration.keepsQuickNote(desktop: desk, panel: target))
            XCTAssertTrue(DesktopGeometry.compatible(main: desk, panel: target, expected: desk.size))
            var pointer = PointerBoundary(rect: desk, initial: CGPoint(x: 1250, y: 780))
            for distance in [140, 82, 25, 9, 4, 1, 0] {
                let location = CGPoint(x: 1511 - distance, y: 981 - distance)
                XCTAssertEqual(pointer.handle(.move, at: location, button: 0), .pass)
            }
            XCTAssertEqual(pointer.lastValid, CGPoint(x: 1511, y: 981))
            XCTAssertEqual(pointer.handle(.down, at: pointer.lastValid, button: 0), .pass)
            XCTAssertEqual(pointer.handle(.up, at: pointer.lastValid, button: 0), .pass)
        }
    }

    func testAutomaticJoinAvoidsConfiguredCornersAndNeverWritesSystemSettings() {
        let corners = DesktopCorner.allCases
        for flags in 0..<16 {
            var actions = [DesktopCorner: Int]()
            for (i, corner) in corners.enumerated() {
                actions[corner] = flags & (1 << i) == 0 ? 0 : (corner == .bottomRight ? 14 : 2)
            }
            let config = CornerLayout(actions: actions)
            let join = config.candidates(size: desk.size)[0]
            let joined = CGRect(origin: join, size: desk.size)
            let blocked = config.blockedCorners(desktop: desk, panel: joined)
            if flags != 15 { XCTAssertTrue(blocked.allSatisfy { actions[$0] == 0 }) }
            XCTAssertTrue(config.keepsQuickNote(desktop: desk, panel: joined))
            let window = CGRect(x: join.x + 32, y: join.y + 60, width: 480, height: 420)
            XCTAssertEqual(DesktopGeometry.migratedOrigin(of: window, panel: joined, desktop: desk),
                           CGPoint(x: 32, y: 60))
        }
        for corner in corners {
            let config = CornerLayout(actions: [corner: 14])
            for origin in config.candidates(size: desk.size) {
                XCTAssertTrue(config.keepsQuickNote(desktop: desk, panel: CGRect(origin: origin, size: desk.size)))
            }
        }
    }

    func testUnreportedDockPreferencesAndSnappedQuickNoteCorner() {
        let config = CornerLayout(actions: [:])
        XCTAssertFalse(config.keepsQuickNote(desktop: desk, panel: desk.offsetBy(dx: 1512, dy: 0)))
        XCTAssertTrue(config.keepsQuickNote(desktop: desk, panel: desk.offsetBy(dx: 1512, dy: -982)))
        XCTAssertFalse(config.keepsQuickNote(desktop: desk, panel: desk.offsetBy(dx: 1512, dy: 976)))
    }
}
