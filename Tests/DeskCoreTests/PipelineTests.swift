#if !SWIFT_PACKAGE
import AppKit
import MetalKit
import ScreenCaptureKit
import XCTest
@testable import NotchDesk

/// 可选的端到端自检。只接受测试进程自身的单一合成窗口，绝不后退到整屏或其他进程。
final class PipelineTests: XCTestCase {
    // 在非隔离环境内消费不可跨 actor 传递的 CMSampleBuffer，只把保留的只读纹理源交给渲染器。
    private static func snapshot(_ filter: SCContentFilter, _ config: SCStreamConfiguration,
                                 pixels: CGSize) async throws -> SurfaceFrame {
        let sample = try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter,
                                                                        configuration: config)
        return try SurfaceFrame(sample: sample, pixels: pixels)
    }

    // 仅验证测试窗口的固定深蓝背景和运动横条。防止单张空白画面被误判成截图成功。
    private func checkPattern(_ still: SurfaceFrame) throws {
        let data = still.buffer
        guard CVPixelBufferLockBaseAddress(data, .readOnly) == kCVReturnSuccess else {
            throw DeskError("无法验证自测图案。")
        }
        defer { CVPixelBufferUnlockBaseAddress(data, .readOnly) }
        let width = CVPixelBufferGetWidth(data)
        let height = CVPixelBufferGetHeight(data)
        let stride = CVPixelBufferGetBytesPerRow(data)
        let pixels = try XCTUnwrap(CVPixelBufferGetBaseAddress(data))
        let corner = pixels.advanced(by: stride * 10 + 40).assumingMemoryBound(to: UInt8.self)
        XCTAssertGreaterThan(corner[0], corner[2])
        XCTAssertGreaterThan(corner[0], 30)
        XCTAssertLessThan(corner[0], 120)
        let row = pixels.advanced(by: stride * (height / 2)).assumingMemoryBound(to: UInt8.self)
        let count = (0..<width).reduce(0) { $0 + (row[4 * $1 + 1] > 110 ? 1 : 0) }
        XCTAssertEqual(Double(count) / Double(width), 0.20, accuracy: 0.01)
    }

    @MainActor func testSelfWindowStreamAndConcurrentStill() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NOTCHDESK_PIPELINE_TEST"] == "YES",
                          "仅在 NotchDesk-Pipeline 方案下执行。")
        let panel = try Panel.inspect()
        let hz = panel.maxFPS >= 120 ? 120 : 60
        let display = try NDVirtualScreen(points: panel.format.points, pixels: panel.format.pixels,
                                          millimeters: panel.mm, hz: UInt32(hz))
        let id = display.identifier
        defer { display.invalidate() }
        for _ in 0..<60 {
            guard CGMainDisplayID() == panel.id, CGDisplayIsInMirrorSet(panel.id) == 0 else {
                throw DeskError("主屏发生变化，取消测试。")
            }
            if let screen = NSScreen.find(id), screen.frame.size == panel.format.points,
               screen.backingScaleFactor == 2, CGDisplayIsActive(id) == 1 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let screen = try XCTUnwrap(NSScreen.find(id))
        guard id != panel.id, CGDisplayIsBuiltin(id) == 0, CGDisplayIsInMirrorSet(id) == 0,
              CGDisplayBounds(id).intersection(panel.initial).isEmpty, screen.frame.size == panel.format.points
        else { throw DeskError("找不到独立虚拟副屏。") }

        try await exercise(panel, screen: screen, id: id, hz: hz)
        display.invalidate()
        for _ in 0..<60 {
            if try onlineDisplays() == [panel.id] { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(try onlineDisplays(), [panel.id])
        XCTAssertEqual(CGMainDisplayID(), panel.id)
    }

    @MainActor private func exercise(_ panel: Panel, screen: NSScreen, id: CGDirectDisplayID,
                                      hz: Int) async throws {
        let rect = screen.frame
        let source = PanelWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        source.isReleasedWhenClosed = false
        source.hasShadow = false
        source.isOpaque = true
        source.backgroundColor = NSColor(srgbRed: 0.09, green: 0.14, blue: 0.25, alpha: 1)
        source.ignoresMouseEvents = true
        source.animationBehavior = .none
        source.level = .floating
        let content = NSView(frame: CGRect(origin: .zero, size: rect.size))
        content.wantsLayer = true
        content.layer?.backgroundColor = source.backgroundColor.cgColor
        let bar = CALayer()
        bar.frame = CGRect(x: 0, y: rect.height * 0.42, width: rect.width * 0.2, height: rect.height * 0.16)
        bar.backgroundColor = NSColor.systemTeal.cgColor
        content.layer?.addSublayer(bar)
        source.contentView = content
        source.setFrame(rect, display: true)
        source.orderFrontRegardless()
        defer { source.orderOut(nil); source.close() }
        let sweep = CABasicAnimation(keyPath: "position.x")
        sweep.fromValue = rect.width * 0.15
        sweep.toValue = rect.width * 0.85
        sweep.autoreverses = true
        sweep.repeatCount = .infinity
        sweep.duration = 0.7
        sweep.preferredFrameRateRange = CAFrameRateRange(minimum: Float(hz), maximum: Float(hz), preferred: Float(hz))
        bar.add(sweep, forKey: "sweep")
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(250))
        let own = try await SCShareableContent.currentProcess
        guard source.screen?.quartzID == id, !source.isKeyWindow, CGMainDisplayID() == panel.id,
              let target = own.windows.first(where: {
                  $0.windowID == CGWindowID(source.windowNumber) &&
                  $0.owningApplication?.processID == getpid() && $0.isOnScreen
              }) else { throw DeskError("无法在当前进程目录中确认合成窗口。") }
        let onlyThis = SCContentFilter(desktopIndependentWindow: target)
        let plan = CapturePlan(id: id, format: panel.format, hz: hz)
        func config() -> SCStreamConfiguration {
            let c = plan.configuration()
            c.showsCursor = false
            c.ignoreShadowsSingleWindow = true
            c.shouldBeOpaque = true
            return c
        }
        let pipe = try MetalPipe()
        let preview = try PanelPreview(panel: panel, hz: hz, pipe: pipe)
        defer { preview.close() }
        let output = preview.presenter
        var errorText: String?
        let sink = StreamSink(pixels: panel.format.pixels, frame: { output.submit($0) },
                              failure: { errorText = $0 })
        let stream = SCStream(filter: onlyThis, configuration: config(), delegate: sink)
        let queue = DispatchQueue(label: "local.NotchDesk.testPipeline", qos: .userInteractive)
        try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        var stopped = false
        defer {
            sink.close()
            if !stopped { stream.stopCapture { _ in } }
        }
        try await Task.sleep(for: .milliseconds(600))
        if let issue = errorText ?? preview.issue { throw DeskError(issue) }
        let prior = output.health.presented
        // 模拟另一个截图客户端同时发起单次捕获，输入仍严格限定到同一测试窗口。
        let still = try await Self.snapshot(onlyThis, config(), pixels: panel.format.pixels)
        try checkPattern(still)
        try await pipe.validate(still)
        let atCapture = output.health.presented
        try await Task.sleep(for: .milliseconds(2200))
        let reading = output.recent
        let after = output.health.presented
        sink.close()
        try await stream.stopCapture()
        stopped = true
        try stream.removeStreamOutput(sink, type: .screen)
        if let issue = errorText ?? preview.issue { throw DeskError(issue) }
        print(String(format: "NDPipeline %d Hz, before %d, after still %d, end %d, SCK %.1f fps, output %.1f fps, median %.1f ms, P95 %.1f ms",
                     hz, Int32(prior), Int32(atCapture), Int32(after), reading.inputFPS, reading.outputFPS,
                     reading.medianMS, reading.p95MS))
        XCTAssertGreaterThan(prior, 0)
        XCTAssertGreaterThan(after, atCapture + 2)
        XCTAssertGreaterThan(reading.outputFPS, 0)
        XCTAssertFalse(preview.window.isKeyWindow)
        XCTAssertEqual(CGMainDisplayID(), panel.id)
    }
}
#endif
