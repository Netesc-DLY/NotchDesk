import XCTest
#if SWIFT_PACKAGE
import DeskCore
#else
@testable import NotchDesk
#endif

final class SubmissionTests: XCTestCase {
    func testOnlyOneWakeAndNewestWinsWhileWaitingForDrawable() throws {
        var jobs = Submission<Int>()
        XCTAssertEqual(jobs.submit(1, at: 0), .open)
        XCTAssertEqual(jobs.submit(2, at: 0.01), .none)
        XCTAssertEqual(jobs.opened(), .draw)
        XCTAssertEqual(jobs.submit(3, at: 0.02), .none)
        XCTAssertEqual(jobs.takeWhenDrawableReady()?.frame, 3)
        XCTAssertNil(jobs.takeWhenDrawableReady())
    }

    func testGPUCompletionUnblocksBeforeActualPresentation() {
        var jobs = Submission<Int>()
        XCTAssertEqual(jobs.submit(11, at: 0), .open)
        XCTAssertEqual(jobs.opened(), .draw)
        XCTAssertEqual(jobs.takeWhenDrawableReady()?.frame, 11)
        XCTAssertEqual(jobs.submit(12, at: 0.01), .draw)
        XCTAssertEqual(jobs.takeWhenDrawableReady()?.frame, 12)
        XCTAssertEqual(jobs.encoding, 2)
        XCTAssertEqual(jobs.submit(13, at: 0.02), .none)
        XCTAssertEqual(jobs.submit(14, at: 0.03), .none)
        XCTAssertEqual(jobs.gpuCompleted(), .draw)
        XCTAssertEqual(jobs.takeWhenDrawableReady()?.frame, 14)
        XCTAssertEqual(jobs.encoding, 2)
        XCTAssertEqual(jobs.health.presented, 0)
        XCTAssertEqual(jobs.didPresent(1, at: 0.04, valid: true), .none)
        XCTAssertEqual(jobs.health.presented, 1)
        XCTAssertEqual(jobs.encoding, 2)
    }

    func testSkippedFinalFrameRetryIsBounded() {
        var jobs = Submission<Int>()
        _ = jobs.submit(1, at: 0)
        _ = jobs.opened()
        for attempt in 1...4 {
            XCTAssertEqual(jobs.takeWhenDrawableReady()?.sequence, 1)
            _ = jobs.gpuCompleted()
            XCTAssertEqual(jobs.didPresent(1, at: Double(attempt) * 0.01, valid: false),
                           attempt < 4 ? .retry : .none)
            XCTAssertFalse(jobs.firstPresented)
        }
        XCTAssertTrue(jobs.health.stalled(at: 4))
    }

    func testSkippedOldFrameCanNeverReplaceANewerFrame() {
        var jobs = Submission<Int>()
        _ = jobs.submit(1, at: 0)
        _ = jobs.opened()
        _ = jobs.takeWhenDrawableReady()
        _ = jobs.gpuCompleted()
        _ = jobs.submit(2, at: 0.01)
        XCTAssertEqual(jobs.didPresent(1, at: 0.02, valid: false), .none)
        XCTAssertEqual(jobs.takeWhenDrawableReady()?.frame, 2)
        _ = jobs.gpuCompleted()
        XCTAssertEqual(jobs.didPresent(2, at: 0.03, valid: true), .none)
        XCTAssertTrue(jobs.firstPresented)
        XCTAssertEqual(jobs.health.presented, 1)
        XCTAssertFalse(jobs.health.stalled(at: 100))
    }

    func testCloseInvalidatesRetriesAndReleasesRetainedSource() {
        final class Frame {}
        var jobs = Submission<Frame>()
        weak var held: Frame?
        do {
            let image = Frame()
            held = image
            _ = jobs.submit(image, at: 0)
            _ = jobs.opened()
            _ = jobs.takeWhenDrawableReady()
        }
        XCTAssertNotNil(held)
        jobs.close()
        XCTAssertNil(held)
        XCTAssertEqual(jobs.gpuCompleted(), .none)
        XCTAssertEqual(jobs.submit(Frame(), at: 1), .none)
        XCTAssertEqual(jobs.didPresent(1, at: 2, valid: true), .none)
        XCTAssertFalse(jobs.firstPresented)
    }
}
