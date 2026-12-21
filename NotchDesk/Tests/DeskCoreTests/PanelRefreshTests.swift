#if !SWIFT_PACKAGE
import AppKit
import MetalKit
import XCTest
import os
@testable import NotchDesk

/// 只在手动选择 NotchDesk-Panel 方案时运行。真实内置屏上显示小块合成内容，不录屏。
final class PanelRefreshTests: XCTestCase {
    @MainActor func testPhysicalPanelDelivery() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NOTCHDESK_PANEL_TEST"] == "YES",
                          "仅在 NotchDesk-Panel 方案下执行。")
        let panel = try Panel.inspect()
        let hz = panel.maxFPS >= 120 ? 120 : 60
        let size = panel.format.pixels
        let pipe = try MetalPipe()
        let preview = try PanelPreview(panel: panel, hz: hz, pipe: pipe)
        defer { preview.close() }
        let presenter = preview.presenter
        let rotation = try (0..<3).map { try makeImage(index: $0, pixels: size) }
        let initial = try SurfaceFrame(buffer: rotation[0], pixels: size)
        try await pipe.validate(initial)
        presenter.submit(initial)
        for _ in 0..<60 {
            if preview.issue != nil || presenter.health.presented > 0 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard presenter.health.presented > 0 else { throw DeskError(preview.issue ?? "内置屏没有有效的呈现时间。") }
        let queue = DispatchQueue(label: "local.NotchDesk.profile", qos: .userInteractive)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        let sent = OSAllocatedUnfairLock(initialState: 0)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / hz),
                       leeway: .microseconds(100))
        timer.setEventHandler {
            let index = sent.withLock { $0 += 1; return $0 }
            if let sample = try? SurfaceFrame(buffer: rotation[index % rotation.count], pixels: size) {
                presenter.submit(sample)
            }
        }
        let before = presenter.health.presented
        timer.resume()
        defer { timer.cancel() }
        for _ in 0..<26 {
            try await Task.sleep(for: .milliseconds(77))
            // 模拟主线程短时繁忙，渲染队列应继续投递。
            usleep(23_000)
        }
        timer.cancel()
        let reading = presenter.recent
        try await Task.sleep(for: .milliseconds(150))
        if let issue = preview.issue { throw DeskError(issue) }
        let shown = presenter.health.presented - before
        let count = sent.withLock { $0 }
        print(String(format: "NDPanel %d Hz, %d submitted, %d presented, 2s input %.1f fps, output %.1f fps, median %.1f ms, P95 %.1f ms",
                     hz, Int32(count), Int32(shown), reading.inputFPS, reading.outputFPS, reading.medianMS, reading.p95MS))
        XCTAssertGreaterThan(count, 0)
        XCTAssertGreaterThan(shown, 0)
        XCTAssertGreaterThan(reading.samples, 0)
        XCTAssertEqual(CGMainDisplayID(), panel.id)
        XCTAssertFalse(preview.window.isKeyWindow)
    }

    private func makeImage(index: Int, pixels: CGSize) throws -> CVPixelBuffer {
        let width = Int(pixels.width)
        let height = Int(pixels.height)
        let attrs = [kCVPixelBufferMetalCompatibilityKey as String: true,
                     kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as [String: Any]
        var ref: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                                          attrs as CFDictionary, &ref)
        guard status == kCVReturnSuccess else { throw DeskError("合成帧分配失败。") }
        let image = try XCTUnwrap(ref)
        CVPixelBufferLockBaseAddress(image, [])
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        let pitch = CVPixelBufferGetBytesPerRow(image)
        let pixelsBase = try XCTUnwrap(CVPixelBufferGetBaseAddress(image)).assumingMemoryBound(to: UInt32.self)
        for y in 0..<height {
            let row = pixelsBase.advanced(by: y * pitch / 4)
            row.initialize(repeating: 0xff182341, count: width)
            if abs(y - height / 2) < height / 40 {
                row.advanced(by: width / 8).initialize(repeating: 0xff60b5ee, count: width * (72 + index) / 100)
            }
        }
        return image
    }
}

/// 以原始像素数绘制到一个小预览窗，可同时测量真实内置屏回调并避开工作桌面的主要区域。
@MainActor
final class PanelPreview {
    let window: PanelWindow
    let presenter: FramePresenter
    var issue: String? { errors.value }

    init(panel: Panel, hz: Int, pipe: MetalPipe) throws {
        let screen = try XCTUnwrap(NSScreen.find(panel.id))
        let size = panel.format.pixels
        let visible = screen.visibleFrame
        let rect = CGRect(x: visible.maxX - 108, y: visible.minY + 14, width: 92, height: 60)
        window = PanelWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.animationBehavior = .none
        window.level = .floating
        window.ignoresMouseEvents = true
        let view = MTKView(frame: CGRect(origin: .zero, size: rect.size), device: pipe.device)
        window.contentView = view
        view.isPaused = true
        view.autoResizeDrawable = false
        view.preferredFramesPerSecond = hz
        view.drawableSize = size
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        let layer = try XCTUnwrap(view.layer as? CAMetalLayer)
        layer.maximumDrawableCount = 2
        layer.displaySyncEnabled = false
        layer.presentsWithTransaction = false
        layer.drawableSize = size
        let errors = PreviewError()
        self.errors = errors
        presenter = FramePresenter(layer: layer, pipe: pipe) { errors.value = $0 }
        presenter.open = { [window] in
            window.orderFrontRegardless()
            view.layoutSubtreeIfNeeded()
            layer.drawableSize = size
            CATransaction.flush()
            return window.screen?.quartzID == panel.id && window.isVisible
        }
    }

    private final class PreviewError { var value: String? }
    private let errors: PreviewError

    func close() {
        presenter.close()
        presenter.open = nil
        window.orderOut(nil)
        window.close()
    }
}
#endif
