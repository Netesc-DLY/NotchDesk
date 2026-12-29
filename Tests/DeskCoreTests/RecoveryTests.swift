import XCTest
#if SWIFT_PACKAGE
import DeskCore
#else
@testable import NotchDesk
#endif

final class RecoveryTests: XCTestCase {
    func testHotKeyDoesNotWaitForTimeout() {
        var clock = WatchdogClock(now: 0)
        XCTAssertEqual(clock.check(at: 0.01, emergency: true), .requestExit)
        clock.beat(at: 1.5)
        XCTAssertEqual(clock.check(at: 1.9), .none)
        XCTAssertEqual(clock.check(at: 2.1), .forceExit)
    }

    func testHungMainThreadAfterHealthyHeartbeats() {
        var clock = WatchdogClock(now: 0)
        for tick in 1...100 {
            clock.beat(at: Double(tick))
            XCTAssertEqual(clock.check(at: Double(tick)), .none)
        }
        XCTAssertEqual(clock.check(at: 104.9), .none)
        XCTAssertEqual(clock.check(at: 105), .requestExit)
        XCTAssertEqual(clock.check(at: 107), .forceExit)
    }

    func testCancelDuringSetupAndLateCallbacks() throws {
        var state = SessionState()
        let first = try XCTUnwrap(state.begin())
        XCTAssertNil(state.begin())
        XCTAssertTrue(state.beginRecovery())
        XCTAssertFalse(state.activate(first))
        XCTAssertFalse(state.beginRecovery())
        XCTAssertNil(state.begin())
        state.finishRecovery()
        let second = try XCTUnwrap(state.begin())
        XCTAssertFalse(state.accepts(first))
        XCTAssertTrue(state.activate(second))
        XCTAssertFalse(state.activate(second))
        XCTAssertTrue(state.beginRecovery())
        state.finishRecovery()
        XCTAssertEqual(state.phase, .idle)
    }

    func testDesktopMayStayStaticIndefinitely() {
        var frames = FrameHealth()
        frames.submit(at: 0)
        frames.present(at: 0.01)
        XCTAssertFalse(frames.stalled(at: 10_000))
        frames.motion(at: 10_001)
        XCTAssertFalse(frames.stalled(at: 10_020))
    }

    func testStallDetectionDoesNotResetWithMoreQueuedFrames() {
        var frames = FrameHealth()
        frames.submit(at: 1)
        frames.submit(at: 2)
        frames.submit(at: 3)
        XCTAssertTrue(frames.stalled(at: 4))
        frames.present(at: 4)
        XCTAssertFalse(frames.stalled(at: 5))
    }

    func testLostCaptureDuringContinuousPointerMotion() {
        var frames = FrameHealth()
        frames.present(at: 0)
        for i in 1...50 { frames.motion(at: Double(i) * 0.1) }
        XCTAssertTrue(frames.stalled(at: 5))
        frames.present(at: 5.01)
        XCTAssertFalse(frames.stalled(at: 5.02))
    }

    func testOlderDrawableCannotMaskALostFinalFrame() {
        var frames = FrameHealth()
        frames.submit(at: 0)
        frames.submit(at: 0.1)
        frames.present(at: 0.2, sequence: 1)
        XCTAssertFalse(frames.stalled(at: 0.3))
        XCTAssertTrue(frames.stalled(at: 3))
        frames.present(at: 3.1, sequence: 2)
        frames.present(at: 3.2, sequence: 1)
        XCTAssertFalse(frames.stalled(at: 40))
    }

    func testRecentFrameMeterDoesNotReportIdleTimeAsDroppedFrames() {
        var meter = FrameMeter()
        for i in 0..<480 {
            let t = Double(i) / 120
            meter.input(at: t)
            meter.display(received: t, at: t + 0.005)
        }
        let reading = meter.reading(at: 4)
        XCTAssertEqual(reading.inputFPS, 120, accuracy: 0.51)
        XCTAssertEqual(reading.outputFPS, 120, accuracy: 0.51)
        XCTAssertEqual(reading.medianMS, 5, accuracy: 0.01)
        XCTAssertEqual(reading.p95MS, 5, accuracy: 0.01)
        let idle = meter.reading(at: 500)
        XCTAssertEqual(idle.inputFPS, 0)
        XCTAssertEqual(idle.outputFPS, 0)
        XCTAssertEqual(idle.samples, 0)
    }

    func testSkippedDrawablesAreNotCountedAndP95ShowsHitches() {
        var meter = FrameMeter()
        for i in 0..<120 {
            let t = Double(i) / 60
            meter.input(at: t)
            if i % 2 == 0 { meter.display(received: t, at: 0) }
            else { meter.display(received: t, at: t + (i % 10 == 1 ? 0.03 : 0.006)) }
        }
        let reading = meter.reading(at: 2)
        XCTAssertEqual(reading.samples, 60)
        XCTAssertEqual(reading.outputFPS, 30, accuracy: 0.1)
        XCTAssertEqual(reading.medianMS, 6, accuracy: 0.01)
        XCTAssertEqual(reading.p95MS, 30, accuracy: 0.01)
    }

    func testStreamIdleSuppressesMotionFalsePositiveButStillCatchesPendingStall() {
        var frames = FrameHealth()
        frames.present(at: 0, sequence: 1)
        for i in 1...100 {
            let t = Double(i) * 0.1
            frames.motion(at: t)
            if i % 5 == 0 { frames.streamIdle(at: t) }
        }
        // SCStream 持续报告 .idle 说明静止桌面采集正常，不应误杀。
        XCTAssertNil(frames.stallReason(at: 10.0, pendingLimit: 5.0, motionLimit: 8.0))
        // 一旦 .idle 停止且持续移动超限，仍能触发保护。
        for i in 101...125 { frames.motion(at: Double(i) * 0.1) }
        XCTAssertEqual(frames.stallReason(at: 12.6, pendingLimit: 5.0, motionLimit: 8.0), .motionWithoutFrames)
        // 若真有新帧提交却长期未完成送显，即便收到 .idle 仍必须报 .pendingFrame。
        frames.submit(at: 13.0)
        frames.streamIdle(at: 18.0)
        XCTAssertEqual(frames.stallReason(at: 18.5, pendingLimit: 5.0, motionLimit: 8.0), .pendingFrame)
    }

    func testZeroPresentedTimeAfterFirstFrameDoesNotFalselyStallHealthySession() {
        var jobs = Submission<Int>()
        _ = jobs.submit(1, at: 0)
        _ = jobs.opened()
        _ = jobs.takeWhenDrawableReady()
        _ = jobs.gpuCompleted()
        _ = jobs.didPresent(1, at: 0.02, valid: true)
        XCTAssertTrue(jobs.firstPresented)

        _ = jobs.submit(2, at: 1.0)
        for attempt in 1...4 {
            XCTAssertEqual(jobs.takeWhenDrawableReady()?.sequence, 2)
            _ = jobs.gpuCompleted()
            XCTAssertEqual(jobs.didPresent(2, at: 1.0 + Double(attempt) * 0.01, valid: false),
                           attempt < 4 ? .retry : .none)
        }
        // presented 统计不计入虚假的 0 时间戳，但也不得误判卡死。
        XCTAssertEqual(jobs.health.presented, 1)
        XCTAssertNil(jobs.health.stallReason(at: 20.0, pendingLimit: 5.0, motionLimit: 8.0))
    }
}
