import AppKit
import MetalKit
import QuartzCore
import os
#if SWIFT_PACKAGE
import DeskCore
#endif

final class PanelWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// MTKView 只负责承载图层。独立队列取得 drawable 和提交命令，绝不在主线程等垂直同步。
final class FramePresenter: @unchecked Sendable {
    private struct State {
        var jobs = Submission<SurfaceFrame>()
        var latency: Double = 0
        var measured = 0
        var meter = FrameMeter()
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "local.NotchDesk.present", qos: .userInteractive,
                                      autoreleaseFrequency: .workItem)
    private let syntheticDisplay: Bool
    private let layer: CAMetalLayer
    private let pipe: MetalPipe
    private let failure: @MainActor (String) -> Void
    @MainActor var open: (() -> Bool)?
    @MainActor var didPresent: (() -> Void)?

    init(layer: CAMetalLayer, pipe: MetalPipe, syntheticDisplay: Bool = false,
         failure: @escaping @MainActor (String) -> Void) {
        self.syntheticDisplay = syntheticDisplay
        self.layer = layer
        self.pipe = pipe
        self.failure = failure
    }

    var health: FrameHealth { lock.withLock { $0.jobs.health } }
    var recent: FrameMeter.Reading {
        // 先复制一份只读快照，再计算分位数，不阻塞帧的提交。
        let review = lock.withLock { $0.meter }
        return review.reading(at: CACurrentMediaTime())
    }
    func motion() { lock.withLock { $0.jobs.motion(at: uptime) } }
    func noteStreamIdle() { lock.withLock { $0.jobs.streamIdle(at: uptime) } }
    var summary: String {
        let s = lock.withLock { ($0.jobs.health, $0.latency, $0.measured) }
        let mean = s.2 > 0 ? String(format: "%.1f ms", s.1 / Double(s.2)) : "—"
        return "接收 \(s.0.submitted) 帧，呈现 \(s.0.presented) 帧，平均送显耗时 \(mean)"
    }

    func submit(_ input: SurfaceFrame) {
        let action = lock.withLock { s in
            s.meter.input(at: input.received)
            return s.jobs.submit(input, at: uptime)
        }
        schedule(action)
    }

    private func schedule(_ action: Submission<SurfaceFrame>.Action) {
        switch action {
        case .none: break
        case .open:
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.lock.withLock({ $0.jobs.isClosed }) else { return }
                guard self.open?() == true else { self.fail("画布无法完整覆盖内置屏。"); return }
                self.schedule(self.lock.withLock { $0.jobs.opened() })
            }
        case .draw:
            queue.async { [weak self] in self?.render() }
        case .retry:
            queue.asyncAfter(deadline: .now() + .milliseconds(9)) { [weak self] in self?.render() }
        }
    }

    private func render() {
        guard !lock.withLock({ $0.jobs.isClosed }) else { return }
        // nextDrawable 可能等待 WindowServer。此时邮箱仍可写，得到 drawable 后再取最新一帧。
        guard let drawable = layer.nextDrawable() else { schedule(.retry); return }
        guard let job = lock.withLock({ $0.jobs.takeWhenDrawableReady() }) else { return }
        do {
            let command = try pipe.encode(job.frame, to: drawable.texture)
            let received = job.frame.received
            let sequence = job.sequence
            drawable.addPresentedHandler { [weak self] shown in
                guard let self else { return }
                // 合成副屏没有可靠的扫描时间，只用于测试回调吞吐。真机使用非零呈现时间。
                let timestamp = self.syntheticDisplay ? CACurrentMediaTime() : shown.presentedTime
                self.presented(sequence, time: timestamp, received: received)
            }
            command.addCompletedHandler { [weak self] buffer in
                guard let self else { return }
                if buffer.status != .completed { self.fail("GPU 未能完成画面渲染。"); return }
                self.schedule(self.lock.withLock { $0.jobs.gpuCompleted() })
            }
            guard !lock.withLock({ $0.jobs.isClosed }) else { return }
            command.present(drawable)
            command.commit()
        } catch { fail(error.localizedDescription) }
    }

    private func presented(_ sequence: UInt64, time: CFTimeInterval, received: CFTimeInterval) {
        let result = lock.withLock { s -> (Bool, Submission<SurfaceFrame>.Action) in
            guard !s.jobs.isClosed else { return (false, .none) }
            let first = !s.jobs.firstPresented
            let action = s.jobs.didPresent(sequence, at: uptime, valid: time > 0)
            s.meter.display(received: received, at: time)
            if time >= received {
                s.latency += (time - received) * 1000
                s.measured += 1
            }
            return (first && s.jobs.firstPresented, action)
        }
        schedule(result.1)
        if result.0 { DispatchQueue.main.async { [weak self] in self?.didPresent?() } }
    }

    func close() { lock.withLock { $0.jobs.close() } }

    private func fail(_ message: String) {
        let report = lock.withLock { s in
            guard !s.jobs.isClosed else { return false }
            s.jobs.close()
            return true
        }
        if report { DispatchQueue.main.async { [failure] in failure(message) } }
    }
}

@MainActor
final class MirrorCanvas {
    static var normalLevel: Int {
        max(NSWindow.Level.mainMenu.rawValue, NSWindow.Level.statusBar.rawValue) + 1
    }
    static var overlayCeiling: Int { NSWindow.Level.screenSaver.rawValue + 2 }
    var windowID: CGWindowID { CGWindowID(window.windowNumber) }
    var currentLevel: Int { window.level.rawValue }
    private let window: PanelWindow
    private let view: MTKView
    private let layout: ActiveLayout
    let presenter: FramePresenter
    private var closed = false
    private var notchGuideLayer: CAShapeLayer?
    private var notchGuideEnabled = false
    private var notchGuideVisible = false
    var health: FrameHealth { presenter.health }
    var firstPresented: (() -> Void)?

    init(layout: ActiveLayout, pixels: CGSize, renderer: MetalPipe, hz: Int,
         lowLatency: Bool = true, colorSpace: ColorSpaceChoice = .displayP3,
         notchGuide: Bool = true, failure: @escaping @MainActor (String) -> Void) throws {
        guard let screen = NSScreen.find(layout.panelID), screen.frame == layout.appKitPanel else {
            throw DeskError("已找不到内置屏画布位置。")
        }
        self.layout = layout
        self.notchGuideEnabled = notchGuide && layout.notch != nil
        // AppKit 的全局原点在左下。物理画布要使用完整 frame，包括安全区上方的两侧。
        let rect = screen.frame
        let window = PanelWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        let view = MTKView(frame: CGRect(origin: .zero, size: rect.size), device: renderer.device)
        self.window = window
        self.view = view
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        window.isMovable = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.animationBehavior = .none
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.level = NSWindow.Level(rawValue: Self.normalLevel)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isExcludedFromWindowsMenu = true
        window.contentView = view
        window.setFrame(rect, display: false)
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = false
        view.drawableSize = pixels
        view.framebufferOnly = true
        view.preferredFramesPerSecond = hz
        view.colorPixelFormat = .bgra8Unorm
        let cgColorSpace = CGColorSpace(name: colorSpace == .displayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB)
        view.colorspace = cgColorSpace
        guard let layer = view.layer as? CAMetalLayer else { throw DeskError("Metal 图层不可用。") }
        layer.isOpaque = false
        layer.colorspace = cgColorSpace
        layer.drawableSize = pixels
        layer.maximumDrawableCount = lowLatency ? 2 : 3
        layer.allowsNextDrawableTimeout = true
        layer.presentsWithTransaction = false
        layer.displaySyncEnabled = !lowLatency
        if notchGuideEnabled, let notch = layout.notch {
            let guide = Self.makeNotchGuideLayer(notch: notch, viewSize: rect.size)
            layer.addSublayer(guide)
            notchGuideLayer = guide
        }
        presenter = FramePresenter(layer: layer, pipe: renderer, syntheticDisplay: CGDisplayIsBuiltin(layout.panelID) == 0, failure: failure)
        presenter.open = { [weak self] in
            guard let self, !self.closed, CGMainDisplayID() == layout.desktopID,
                  NSScreen.find(layout.panelID)?.frame == layout.appKitPanel else { return false }
            self.window.setFrame(layout.appKitPanel, display: false)
            self.window.orderFrontRegardless()
            self.view.layoutSubtreeIfNeeded()
            layer.drawableSize = pixels
            CATransaction.flush()
            return self.positioned
        }
        presenter.didPresent = { [weak self] in
            guard let self, !self.closed else { return }
            // 首帧已上屏再标为不透明，避免后续每次合成都混合底下的物理桌面。
            self.window.isOpaque = true
            self.view.layer?.isOpaque = true
            let notify = self.firstPresented
            self.firstPresented = nil
            notify?()
        }
    }

    var positioned: Bool {
        window.frame == layout.appKitPanel && window.screen?.quartzID == layout.panelID &&
        window.isVisible && window.ignoresMouseEvents
    }

    private static func makeNotchGuideLayer(notch: NotchGeometry, viewSize: CGSize) -> CAShapeLayer {
        // 在物理刘海下方边缘绘制极细的半透明指示条，仅当光标进入遮挡区时淡入。
        let barHeight: CGFloat = 3
        let barWidth = max(24, notch.width - 24)
        let x = notch.notchRect.midX - barWidth / 2
        let y = viewSize.height - notch.height - barHeight - 2
        let guide = CAShapeLayer()
        guide.path = CGPath(roundedRect: CGRect(x: x, y: y, width: barWidth, height: barHeight),
                            cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
        guide.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor
        guide.opacity = 0
        guide.zPosition = 10
        return guide
    }

    func updatePointerGuide(at quartzPoint: CGPoint) {
        guard notchGuideEnabled, let notch = layout.notch, let guide = notchGuideLayer else { return }
        let shouldShow = notch.containsPointer(quartzPoint, desktopOrigin: layout.desktop.origin, margin: 4)
        guard shouldShow != notchGuideVisible else { return }
        notchGuideVisible = shouldShow
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.14)
        guide.opacity = shouldShow ? 0.9 : 0
        CATransaction.commit()
    }

    func submit(_ frame: SurfaceFrame) { presenter.submit(frame) }
    private var selecting = false
    func noteMotion() { if !selecting { presenter.motion() } }

    func applyOverlayPolicy(_ policy: OverlayPolicy) {
        guard !closed else { return }
        // 双屏同时存在选区时，将虚拟屏的实时选区置于物理屏的重复遮罩上方。
        // 只操作自己的窗口，不激活、不改动微信和有道的焦点、键盘、剪贴板。
        selecting = !policy.selecting.isEmpty
        let desired = policy.coverLevel ?? Self.normalLevel
        if window.level.rawValue != desired { window.level = .init(rawValue: desired) }
        if policy.duplicateID != nil {
            // 两份有道选区已在系统允许的最高应用层。让画布在同层排到物理副本前面。
            // 窗口不可成为 key/main 且忽略鼠标，有道仍在虚拟主屏接收原生拖动和 Esc。
            window.orderFrontRegardless()
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        presenter.close()
        presenter.open = nil
        presenter.didPresent = nil
        firstPresented = nil
        window.orderOut(nil)
        window.close()
    }
}
