import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import os
#if SWIFT_PACKAGE
import DeskCore
#endif

struct CapturePlan {
    let id: CGDirectDisplayID
    let format: RetinaSize
    let hz: Int

    func configuration() -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = Int(format.pixels.width)
        c.height = Int(format.pixels.height)
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.captureResolution = .best
        c.captureDynamicRange = .SDR
        c.colorSpaceName = CGColorSpace.sRGB
        // 虚拟显示器已经指定 60/120 Hz，以实际刷新为准，避免两道帧率限制相互错过。
        c.minimumFrameInterval = .zero
        c.queueDepth = 4
        c.showsCursor = true
        c.showMouseClicks = false
        c.capturesAudio = false
        c.captureMicrophone = false
        c.scalesToFit = false
        c.streamName = "NotchDesk · 本机虚拟桌面"
        return c
    }

    func filter() async throws -> SCContentFilter {
        // SCK 的显示列表可能晚于 CG 和 NSScreen 发布，始终按 ID 查找，绝不回退到第一块屏。
        for _ in 0..<16 {
            try Task.checkCancellation()
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            try Task.checkCancellation()
            if let display = content.displays.first(where: { $0.displayID == id }),
               CGDisplayIsBuiltin(id) == 0, CGDisplayIsActive(id) == 1 {
                let filter = SCContentFilter(display: display, excludingWindows: [])
                filter.includeMenuBar = true
                if filter.pointPixelScale == 2 && filter.contentRect.size == format.points {
                    return filter
                }
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        throw DeskError("屏幕录制服务未列出正确尺寸的虚拟屏，请检查录屏权限后重启应用。")
    }

    func preflight(on renderer: MetalPipe) async throws {
        let filter = try await filter()
        try Task.checkCancellation()
        let sample = try await SCScreenshotManager.captureSampleBuffer(
            contentFilter: filter, configuration: configuration())
        try Task.checkCancellation()
        try await renderer.validate(SurfaceFrame(sample: sample, pixels: format.pixels))
    }
}

final class StreamSink: NSObject, SCStreamDelegate, SCStreamOutput, @unchecked Sendable {
    private struct State {
        var ended = false
        var suspension: UInt64?
        var generation: UInt64 = 0
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let pixels: CGSize
    private let frame: @Sendable (SurfaceFrame) -> Void
    private let failure: @MainActor (String) -> Void

    init(pixels: CGSize, frame: @escaping @Sendable (SurfaceFrame) -> Void,
         failure: @escaping @MainActor (String) -> Void) {
        self.pixels = pixels
        self.frame = frame
        self.failure = failure
    }

    func close() {
        state.withLock { $0.ended = true }
    }

    private func fail(_ message: String, suspension: UInt64? = nil) {
        let shouldReport = state.withLock { current in
            guard !current.ended, suspension == nil || current.suspension == suspension else { return false }
            current.ended = true
            return true
        }
        if shouldReport {
            DispatchQueue.main.async { [failure] in failure(message) }
        }
    }

    private func suspendBriefly() {
        // 并发截图可能使更新短暂停顿。只保留最近已呈现的画面，重复暂停通知不能延长限时。
        let ticket = state.withLock { current -> UInt64? in
            guard !current.ended, current.suspension == nil else { return nil }
            current.generation &+= 1
            current.suspension = current.generation
            return current.generation
        }
        guard let ticket else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(350)) { [weak self] in
            self?.fail("录屏更新暂停后未及时恢复。", suspension: ticket)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        fail("录屏流已中断（\((error as NSError).code)）。")
    }

    static func status(of sample: CMSampleBuffer) -> SCFrameStatus? {
        guard let array = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false),
              CFArrayGetCount(array) > 0 else { return nil }
        // 直接读取状态，避免逐帧桥接所有脏区域和窗口元数据。
        let info = unsafeBitCast(CFArrayGetValueAtIndex(array, 0), to: NSDictionary.self)
        guard let value = info[SCStreamFrameInfo.status.rawValue] as? NSNumber else { return nil }
        return SCFrameStatus(rawValue: value.intValue)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        accept(sample, type: type)
    }

    func accept(_ sample: CMSampleBuffer, type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, let status = Self.status(of: sample) else { return }
        switch status {
        case .idle: return
        case .started: if CMSampleBufferGetImageBuffer(sample) == nil { return }
        case .complete: break
        case .suspended:
            suspendBriefly()
            return
        case .blank, .stopped:
            fail("录屏服务已停止或返回空白屏幕。")
            return
        @unknown default: fail("未知的录屏帧状态。"); return
        }
        do {
            let incoming = try SurfaceFrame(sample: sample, pixels: pixels)
            // 采集队列直接投递到渲染器的单槽邮箱，无需等待主线程。
            let active = state.withLock { current in
                current.suspension = nil
                return !current.ended
            }
            if active { frame(incoming) }
        } catch { fail(error.localizedDescription) }
    }
}

@MainActor
final class DesktopCapture {
    private let stream: SCStream
    private let sink: StreamSink
    private let samples = DispatchQueue(label: "local.NotchDesk.frames", qos: .userInteractive)
    private var closed = false

    init(plan: CapturePlan, filter: SCContentFilter,
         frame: @escaping @Sendable (SurfaceFrame) -> Void,
         failure: @escaping @MainActor (String) -> Void) throws {
        let receiver = StreamSink(pixels: plan.format.pixels, frame: frame, failure: failure)
        sink = receiver
        stream = SCStream(filter: filter, configuration: plan.configuration(), delegate: receiver)
        try stream.addStreamOutput(receiver, type: .screen, sampleHandlerQueue: samples)
    }

    func start() async throws {
        try Task.checkCancellation()
        try await stream.startCapture()
        if closed || Task.isCancelled {
            try? await stream.stopCapture()
            throw CancellationError()
        }
    }

    func stop() {
        guard !closed else { return }
        closed = true
        sink.close()
        // 不等待 WindowServer 或 SCStream 完成。退出和休眠时，优先恢复用户桌面。
        let live = stream
        let receiver = sink
        live.stopCapture { _ in
            try? live.removeStreamOutput(receiver, type: .screen)
        }
    }
}
