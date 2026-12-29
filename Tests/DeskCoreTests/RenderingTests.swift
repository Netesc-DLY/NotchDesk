import XCTest
import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import IOSurface
import Metal
import os
#if SWIFT_PACKAGE
import DeskCore
import DisplayBridge
#endif
@testable import NotchDesk

final class RenderingTests: XCTestCase {
    func testConfigurationIsRetinaSDRWithoutAudio() throws {
        let format = try XCTUnwrap(RetinaSize(points: CGSize(width: 1512, height: 982),
                                              pixels: CGSize(width: 3024, height: 1964)))
        for hz in [60, 120] {
            let config = CapturePlan(id: 0, format: format, hz: hz).configuration()
            XCTAssertEqual(config.width, 3024)
            XCTAssertEqual(config.height, 1964)
            XCTAssertEqual(config.minimumFrameInterval, .zero)
            XCTAssertEqual(config.pixelFormat, kCVPixelFormatType_32BGRA)
            XCTAssertEqual(config.captureDynamicRange, .SDR)
            XCTAssertEqual(config.colorSpaceName, CGColorSpace.displayP3)
            XCTAssertFalse(config.capturesAudio)
            XCTAssertFalse(config.captureMicrophone)
            XCTAssertTrue(config.showsCursor)
            XCTAssertLessThanOrEqual(config.queueDepth, 4)
            let srgb = CapturePlan(id: 0, format: format, hz: hz, colorSpace: .sRGB).configuration()
            XCTAssertEqual(srgb.colorSpaceName, CGColorSpace.sRGB)
            let saving = CapturePlan(id: 0, format: format, hz: hz).configuration(limit: 60)
            XCTAssertEqual(saving.minimumFrameInterval, hz == 120 ? CMTime(value: 1, timescale: 60) : .zero)
            XCTAssertEqual(saving.width, config.width)
            XCTAssertEqual(saving.height, config.height)
            XCTAssertFalse(saving.capturesAudio)
            XCTAssertFalse(saving.captureMicrophone)
            XCTAssertTrue(saving.showsCursor)
        }
    }

    func testObjectiveCBridgeRejectsInvalidDimensionsWithoutCreatingDisplay() {
        let original = CGMainDisplayID()
        XCTAssertTrue(NDVirtualScreen.isAvailable)
        XCTAssertThrowsError(try NDVirtualScreen(points: .zero, pixels: .zero,
                                                  millimeters: CGSize(width: 300, height: 200), hz: 60))
        XCTAssertFalse(NDIsOwnParent(getpid()))
        XCTAssertEqual(CGMainDisplayID(), original)
    }

    @MainActor func testBorderlessCanvasAcceptsUnconstrainedFrameWithoutOrderingIn() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let w = PanelWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        defer { w.close() }
        XCTAssertEqual(w.constrainFrameRect(screen.frame, to: screen), screen.frame)
        XCTAssertFalse(w.canBecomeMain)
        XCTAssertFalse(w.canBecomeKey)
        XCTAssertFalse(w.isVisible)
    }

    @MainActor func testHiddenCanvasPlacementForEveryCornerAndFallback() {
        let size = CGSize(width: 1512, height: 982)
        let w = PanelWindow(contentRect: CGRect(origin: .zero, size: size),
                            styleMask: .borderless, backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        w.ignoresMouseEvents = true
        defer { w.close() }
        for corner in DesktopCorner.allCases {
            let actions = Dictionary(uniqueKeysWithValues: DesktopCorner.allCases.map {
                ($0, $0 == corner ? 0 : 2)
            })
            let layout = CornerLayout(actions: actions)
            XCTAssertEqual(layout.preferred, corner)
            for offset in layout.candidates(size: size) {
                let frame = DesktopGeometry.appKitRect(quartz: CGRect(origin: offset, size: size),
                                                       mainHeight: size.height)
                w.setFrame(frame, display: false)
                XCTAssertEqual(w.frame, frame)
                XCTAssertTrue(w.ignoresMouseEvents)
                XCTAssertFalse(w.isVisible)
            }
        }
    }

    private func makePixels(width: Int, height: Int) throws -> CVPixelBuffer {
        var image: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                                         kCVPixelBufferMetalCompatibilityKey as String: true]
        let result = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                         attributes as CFDictionary, &image)
        XCTAssertEqual(result, kCVReturnSuccess)
        return try XCTUnwrap(image)
    }

    private func makeSample(_ image: CVPixelBuffer) throws -> CMSampleBuffer {
        var description: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image,
                                                                   formatDescriptionOut: &description)
        XCTAssertEqual(status, noErr)
        let format = try XCTUnwrap(description)
        var sample: CMSampleBuffer?
        var time = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero,
                                       decodeTimeStamp: .invalid)
        XCTAssertEqual(CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: image, formatDescription: format,
            sampleTiming: &time, sampleBufferOut: &sample), noErr)
        return try XCTUnwrap(sample)
    }

    private func mark(_ sample: CMSampleBuffer, _ status: SCFrameStatus) throws {
        let attachments = try XCTUnwrap(CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true))
        let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        let key = SCStreamFrameInfo.status.rawValue as CFString
        let number = NSNumber(value: status.rawValue)
        CFDictionarySetValue(dict, Unmanaged.passUnretained(key).toOpaque(),
                             Unmanaged.passUnretained(number).toOpaque())
    }

    func testMissingAndIdleStatusInSampleAttachments() throws {
        let sample = try makeSample(makePixels(width: 64, height: 32))
        XCTAssertNil(StreamSink.status(of: sample))
        for status in [SCFrameStatus.idle, .started, .complete, .stopped, .suspended, .blank] {
            try mark(sample, status)
            XCTAssertEqual(StreamSink.status(of: sample), status)
        }
    }

    @MainActor func testScreenSamplesGoDirectlyToRendererWithoutCopying() async throws {
        let old = try makeSample(makePixels(width: 64, height: 32))
        let new = try makeSample(makePixels(width: 64, height: 32))
        let latest = OSAllocatedUnfairLock<SurfaceFrame?>(initialState: nil)
        let displayed = expectation(description: "two valid samples")
        displayed.expectedFulfillmentCount = 2
        displayed.assertForOverFulfill = true
        let sink = StreamSink(pixels: CGSize(width: 64, height: 32), frame: { image in
            latest.withLock { $0 = image }
            displayed.fulfill()
        }, failure: { XCTFail($0) })
        try mark(old, .complete)
        sink.accept(old, type: .screen)
        try mark(new, .complete)
        sink.accept(new, type: .screen)
        sink.accept(old, type: .audio)
        try mark(old, .idle)
        sink.accept(old, type: .screen)
        await fulfillment(of: [displayed], timeout: 2)
        XCTAssertTrue(latest.withLock { $0?.buffer } === CMSampleBufferGetImageBuffer(new))
        sink.close()
        try mark(old, .stopped)
        sink.accept(old, type: .screen)
    }

    @MainActor func testBlankScreenRejectsSubsequentFramesAndReportsOnce() async throws {
        let sample = try makeSample(makePixels(width: 64, height: 32))
        let failed = expectation(description: "one terminal callback")
        failed.assertForOverFulfill = true
        let sink = StreamSink(pixels: CGSize(width: 64, height: 32), frame: { _ in
            XCTFail("已经失效的输入不能显示")
        }, failure: { _ in failed.fulfill() })
        for status in [SCFrameStatus.blank, .suspended, .stopped, .complete] {
            try mark(sample, status)
            sink.accept(sample, type: .screen)
        }
        await fulfillment(of: [failed], timeout: 2)
    }

    @MainActor func testShortSuspensionResumesWithoutTearingDownTheDesktop() async throws {
        let sample = try makeSample(makePixels(width: 64, height: 32))
        let count = OSAllocatedUnfairLock(initialState: 0)
        let sink = StreamSink(pixels: CGSize(width: 64, height: 32),
                              frame: { _ in count.withLock { $0 += 1 } }, failure: { XCTFail($0) })
        for status in [SCFrameStatus.complete, .suspended, .suspended, .complete] {
            try mark(sample, status)
            sink.accept(sample, type: .screen)
        }
        try await Task.sleep(for: .milliseconds(420))
        sink.accept(sample, type: .screen)
        XCTAssertEqual(count.withLock { $0 }, 3)
        sink.close()
    }

    @MainActor func testIdleAfterBriefPauseKeepsTheLastUsableFrameWithoutReplayingIt() async throws {
        let sample = try makeSample(makePixels(width: 64, height: 32))
        let count = OSAllocatedUnfairLock(initialState: 0)
        let sink = StreamSink(pixels: CGSize(width: 64, height: 32),
                              frame: { _ in count.withLock { $0 += 1 } }, failure: { XCTFail($0) })
        defer { sink.close() }
        for status in [SCFrameStatus.complete, .suspended, .idle, .idle] {
            try mark(sample, status)
            sink.accept(sample, type: .screen)
        }
        try await Task.sleep(for: .milliseconds(430))
        XCTAssertEqual(count.withLock { $0 }, 1)
        try mark(sample, .complete)
        sink.accept(sample, type: .screen)
        XCTAssertEqual(count.withLock { $0 }, 2)
    }

    @MainActor func testSuspensionHasDeadlineAndCloseCancelsPendingFailure() async throws {
        let sample = try makeSample(makePixels(width: 64, height: 32))
        let failed = expectation(description: "只报告一次持续暂停")
        failed.assertForOverFulfill = true
        let first = StreamSink(pixels: CGSize(width: 64, height: 32), frame: { _ in XCTFail() },
                               failure: { _ in failed.fulfill() })
        let closed = StreamSink(pixels: CGSize(width: 64, height: 32), frame: { _ in XCTFail() },
                                failure: { _ in XCTFail("已关闭的流不得触发迟到的失败回调。") })
        try mark(sample, .suspended)
        closed.accept(sample, type: .screen)
        closed.close()
        for _ in 0..<6 { first.accept(sample, type: .screen) }
        try mark(sample, .idle)
        first.accept(sample, type: .screen) // 从未收到可用画面，idle 不能取消超时保护。
        await fulfillment(of: [failed], timeout: 1.5)
        try mark(sample, .complete)
        first.accept(sample, type: .screen)
    }

    func testDimensionMismatchFailsBeforeRendering() throws {
        let image = try makePixels(width: 300, height: 200)
        XCTAssertThrowsError(try SurfaceFrame(buffer: image, pixels: CGSize(width: 150, height: 100)))
    }

    @MainActor func testBurstThroughSampleReceiverAndMetalDrawsOnlyNewestImage() throws {
        let width = 3024
        let height = 1964
        let size = CGSize(width: width, height: height)
        let queue = OSAllocatedUnfairLock(initialState: Submission<SurfaceFrame>())
        let sink = StreamSink(pixels: size, frame: { frame in
            queue.withLock { _ = $0.submit(frame, at: uptime) }
        }, failure: { XCTFail($0) })
        defer { sink.close() }
        let pipe = try MetalPipe()
        let output = try pipe.offscreen(size, storage: .shared)
        let images = try (0..<2).map { number -> CMSampleBuffer in
            let buffer = try makePixels(width: width, height: height)
            XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
            memset(base, number == 0 ? 0x32 : 0xa7, CVPixelBufferGetBytesPerRow(buffer) * height)
            CVPixelBufferUnlockBaseAddress(buffer, [])
            let sample = try makeSample(buffer)
            try mark(sample, .complete)
            return sample
        }
        // 模拟 drawable 暂不可用。连续送入 120 个合成样本，只应映射并绘制最后的内容。
        for i in 0..<120 { sink.accept(images[i % 2], type: .screen) }
        XCTAssertEqual(queue.withLock { $0.opened() }, .draw)
        let job = try XCTUnwrap(queue.withLock { $0.takeWhenDrawableReady() })
        XCTAssertEqual(job.sequence, 120)
        XCTAssertTrue(job.frame.buffer === CMSampleBufferGetImageBuffer(images[1]))
        let command = try pipe.encode(job.frame, to: output)
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        var pixel: UInt32 = 0
        output.getBytes(&pixel, bytesPerRow: 4,
                        from: MTLRegionMake2D(width - 1, height - 1, 1, 1), mipmapLevel: 0)
        // 桌面片元保留源 RGB 并强制输出不透明，避免物理桌面透出。
        XCTAssertEqual(pixel, 0xffa7a7a7)
        XCTAssertEqual(queue.withLock { $0.gpuCompleted() }, .none)
        XCTAssertNil(queue.withLock { $0.takeWhenDrawableReady() })
        queue.withLock { $0.close() }
    }

    // 只在测试中写合成图和回读 GPU 输出，绝不访问真实屏幕图像。
    func testFullResolutionGPUAndIOSurfaceIdentity() throws {
        let width = 3024, height = 1964
        let pixels = CGSize(width: width, height: height)
        let image = try makePixels(width: width, height: height)
        let markers: [(Int, Int, UInt32)] = [
            (0, 0, 0xffdf2201), (width - 1, 0, 0xff240ace), (0, height - 1, 0xff0bc85f),
            (width - 1, height - 1, 0xffbaad36), (width / 2, height / 2, 0xff2dffa9),
            (1, 1, 0xff131313), (width - 2, height - 2, 0xff6a2f7e)
        ]
        XCTAssertEqual(CVPixelBufferLockBaseAddress(image, []), kCVReturnSuccess)
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(image))
        let stride = CVPixelBufferGetBytesPerRow(image)
        memset(base, 0, stride * height)
        for (x, y, color) in markers {
            base.storeBytes(of: color, toByteOffset: y * stride + x * 4, as: UInt32.self)
        }
        CVPixelBufferUnlockBaseAddress(image, [])
        let source = try SurfaceFrame(sample: makeSample(image), pixels: pixels)
        let pipe = try MetalPipe()
        let (wrapper, texture) = try pipe.map(source)
        let backing = try XCTUnwrap(texture.iosurface)
        XCTAssertEqual(IOSurfaceGetID(backing), IOSurfaceGetID(source.surface))
        withExtendedLifetime(wrapper) {}
        let target = try pipe.offscreen(pixels, storage: .shared)
        let command = try pipe.encode(source, to: target)
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        for (x, y, expected) in markers {
            var pixel: UInt32 = 0
            target.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(x, y, 1, 1), mipmapLevel: 0)
            XCTAssertEqual(pixel, expected, "错位或通道不符，位置 (\(x), \(y))")
        }
    }
}
