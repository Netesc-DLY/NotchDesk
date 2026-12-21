#if !SWIFT_PACKAGE
import XCTest
import AppKit
import ScreenCaptureKit
import MetalKit
import os
@testable import NotchDesk

/// 单独的 Xcode 测试方案。只短暂添加扩展副屏，在副屏上呈现合成帧。
/// 不调用重排、录屏、AX 或鼠标控制 API。
final class VirtualPanelTests: XCTestCase {
    @MainActor func testRetinaSecondary() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NOTCHDESK_SECONDARY_TEST"] == "YES",
                          "必须手动选中 NotchDesk-Secondary 方案。")
        let panel = try Panel.inspect()
        for hz in [60, 120] where hz <= panel.maxFPS {
            try await probe(panel, hz: hz)
            XCTAssertEqual(CGMainDisplayID(), panel.id)
            XCTAssertEqual(CGDisplayBounds(panel.id), panel.initial)
        }
    }

    @MainActor private func probe(_ panel: Panel, hz: Int) async throws {
        let candidate = try NDVirtualScreen(points: panel.format.points, pixels: panel.format.pixels,
                                            millimeters: panel.mm, hz: UInt32(hz))
        let id = candidate.identifier
        defer { candidate.invalidate() }
        guard id != panel.id else { XCTFail("没有得到独立的虚拟显示器"); return }
        for _ in 0..<55 {
            guard CGMainDisplayID() == panel.id, CGDisplayIsInMirrorSet(panel.id) == 0 else {
                throw DeskError("主屏发生非预期改变，立即注销测试屏。")
            }
            if CGDisplayIsActive(id) == 1, let screen = NSScreen.find(id),
               let m = CGDisplayCopyDisplayMode(id), screen.frame.size == panel.format.points,
               m.pixelWidth == Int(panel.format.pixels.width), m.pixelHeight == Int(panel.format.pixels.height) {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let screen = try XCTUnwrap(NSScreen.find(id))
        let m = try XCTUnwrap(CGDisplayCopyDisplayMode(id))
        try await presentSyntheticFrame(on: screen, virtualID: id, panel: panel, hz: hz)
        try await Task.sleep(for: .milliseconds(200))
        let margin = DesktopGeometry.reservedTop(frame: screen.frame, visible: screen.visibleFrame)
        let inset = DesktopLayout.standardTitleInset(on: screen)
        print("NDProbe \(hz) Hz requested, \(m.width)x\(m.height) pt, \(m.pixelWidth)x\(m.pixelHeight) px, reported \(m.refreshRate) Hz, scale \(screen.backingScaleFactor), safe \(screen.safeAreaInsets.top), top \(margin), titled inset \(inset)")
        if margin <= 1 { XCTAssertLessThanOrEqual(inset, 1) }
        XCTAssertEqual(CGMainDisplayID(), panel.id)
        XCTAssertEqual(CGDisplayIsInMirrorSet(id), 0)
        XCTAssertEqual(screen.safeAreaInsets.top, 0)
        XCTAssertEqual(screen.backingScaleFactor, 2)
        XCTAssertTrue(panel.format.accepts(width: m.width, height: m.height, pixelWidth: m.pixelWidth,
                                           pixelHeight: m.pixelHeight, refresh: m.refreshRate, requested: hz))
        candidate.invalidate()
        for _ in 0..<55 {
            if try !onlineDisplays().contains(id) && NSScreen.find(id) == nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(try onlineDisplays(), [panel.id])
        XCTAssertNil(NSScreen.find(id))
        _ = try Panel.inspect()
        print("NDProbe \(hz) Hz removed; built-in display unchanged.")
    }

    @MainActor private func presentSyntheticFrame(on screen: NSScreen, virtualID: CGDirectDisplayID,
                                                  panel: Panel, hz: Int) async throws {
        let secondary = CGDisplayBounds(virtualID)
        guard CGMainDisplayID() == panel.id, CGDisplayIsInMirrorSet(virtualID) == 0,
              secondary.intersection(panel.initial).isEmpty,
              screen.frame == DesktopGeometry.appKitRect(quartz: secondary, mainHeight: panel.initial.height)
        else { throw DeskError("测试画布无法隔离在副屏上。") }
        // 为避免覆盖真实桌面，本测试只在临时副屏上扮演输出端。
        let reversed = ActiveLayout(desktopID: panel.id, panelID: virtualID, desktop: panel.initial,
                                    panel: secondary, appKitPanel: screen.frame, topInset: 0)
        let renderer = try MetalPipe()
        var errorMessage: String?
        let canvas = try MirrorCanvas(layout: reversed, pixels: panel.format.pixels,
                                      renderer: renderer, hz: hz) { errorMessage = $0 }
        defer { canvas.close() }
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferMetalCompatibilityKey as String: true,
                                     kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
        let result = CVPixelBufferCreate(nil, Int(panel.format.pixels.width), Int(panel.format.pixels.height),
                                         kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer)
        guard result == kCVReturnSuccess else { throw DeskError("无法创建合成帧。") }
        let frame = try SurfaceFrame(buffer: XCTUnwrap(buffer), pixels: panel.format.pixels)
        try await renderer.validate(frame)
        canvas.submit(frame)
        for _ in 0..<80 {
            if canvas.health.presented > 0 || errorMessage != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        if let errorMessage { throw DeskError(errorMessage) }
        guard canvas.health.presented > 0, canvas.positioned else {
            throw DeskError("未收到副屏的 Metal 呈现回调。")
        }
        print("NDProbe secondary MTKView presented, main unchanged, \(hz) Hz")
        // 同一缓冲的合成帧按目标节奏投递。测试线程周期性繁忙，模拟窗口处理与事件争用。
        let destination = canvas.presenter
        let image = try XCTUnwrap(buffer)
        let format = panel.format.pixels
        let queue = DispatchQueue(label: "NotchDesk.Tests.synthetic", qos: .userInteractive)
        let producer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        let sent = OSAllocatedUnfairLock(initialState: 0)
        let period = DispatchTimeInterval.nanoseconds(1_000_000_000 / hz)
        producer.schedule(deadline: .now(), repeating: period, leeway: .microseconds(100))
        producer.setEventHandler {
            guard let f = try? SurfaceFrame(buffer: image, pixels: format) else { return }
            sent.withLock { $0 += 1 }
            destination.submit(f)
        }
        let before = canvas.health.presented
        producer.resume()
        let start = CACurrentMediaTime()
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(77))
            // 只在独立 XCTest 宿主模拟主线程被占用，不移动桌面窗口。
            usleep(23_000)
        }
        producer.cancel()
        let duration = CACurrentMediaTime() - start
        try await Task.sleep(for: .milliseconds(100))
        let shown = canvas.health.presented - before
        let count = sent.withLock { $0 }
        let fps = Double(shown) / duration
        print("NDPerf \(hz)Hz source \(count) presented \(shown) fps \(String(format: "%.1f",fps)) \(canvas.presenter.summary)")
        XCTAssertGreaterThan(fps, Double(hz) * 0.5)
        if let errorMessage { throw DeskError(errorMessage) }
        try await verifyOverlayIsolation(on: screen, id: virtualID, canvas: canvas,
                                         family: hz == 60 ? .weChat : .youdao)
        // 仅获取本进程可见的脱敏目录，检查 SCK 的尺寸，不启动录屏。
        let own = try await SCShareableContent.currentProcess
        if let display = own.displays.first(where: { $0.displayID == virtualID }) {
            let filter = SCContentFilter(display: display, excludingWindows: [])
            print("NDProbe SCContentFilter \(filter.contentRect.size) scale \(filter.pointPixelScale)")
            XCTAssertEqual(filter.contentRect.size, panel.format.points)
            XCTAssertEqual(filter.pointPixelScale, 2)
        }
    }

    /// 在同一个临时副屏内划分两块区域，使用本测试进程自己的 NSWindow 模拟选区。
    /// 不触发微信或有道的真实操作，不触碰用户的桌面画面、焦点和剪贴板。
    @MainActor private func verifyOverlayIsolation(on screen: NSScreen, id: CGDirectDisplayID,
                                                  canvas: MirrorCanvas, family: Companion) async throws {
        let rect = CGDisplayBounds(id)
        let halves = rect.divided(atDistance: rect.width / 2, from: .minXEdge)
        let layout = ActiveLayout(desktopID: id, panelID: id, desktop: halves.slice,
                                  panel: halves.remainder, appKitPanel: screen.frame, topInset: 0)
        let base = MirrorCanvas.normalLevel
        let high = family == .youdao ? Int(CGWindowLevelForKey(.maximumWindow)) : base + 8
        let expected = family == .youdao ? high : high + 1
        var last = OverlayPolicy.idle
        let monitor = OverlayMonitor(layout: layout, canvasID: canvas.windowID, baseLevel: base,
                                     ceiling: MirrorCanvas.overlayCeiling) { state in
            last = state
            canvas.applyOverlayPolicy(state)
        }
        monitor.replaceOwners([getpid(): family])
        var masks: [PanelWindow] = []
        defer {
            monitor.close()
            for mask in masks { mask.orderOut(nil); mask.close() }
            canvas.applyOverlayPolicy(.idle)
        }
        let pasteboardChange = NSPasteboard.general.changeCount
        for half in [halves.slice, halves.remainder] {
            let frame = DesktopGeometry.appKitRect(quartz: half, mainHeight: CGDisplayBounds(CGMainDisplayID()).height)
            guard screen.frame.contains(frame) else { throw DeskError("模拟选区必须完全位于副屏。") }
            let mask = PanelWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            mask.isReleasedWhenClosed = false
            mask.hasShadow = false
            mask.ignoresMouseEvents = true
            mask.backgroundColor = .systemTeal
            mask.level = NSWindow.Level(rawValue: high)
            mask.setFrame(frame, display: false)
            mask.orderFrontRegardless()
            masks.append(mask)
        }
        monitor.expedite()
        for _ in 0..<60 {
            if last.coverLevel == expected { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard last.selecting == [family], canvas.currentLevel == expected,
              masks.allSatisfy({ $0.level.rawValue == high && !$0.isKeyWindow }) else {
            throw DeskError("模拟双屏遮罩隔离未生效，状态 \(last)，画布层级 \(canvas.currentLevel)。")
        }
        if family == .youdao {
            let duplicate = CGWindowID(masks[1].windowNumber)
            XCTAssertEqual(last.duplicateID, duplicate)
            func mirrorAboveDuplicate() -> Bool {
                let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] ?? []
                let ids = info.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
                guard let ours = ids.firstIndex(of: canvas.windowID), let theirs = ids.firstIndex(of: duplicate)
                else { return false }
                return ours < theirs
            }
            for _ in 0..<40 {
                if mirrorAboveDuplicate() { break }
                try await Task.sleep(for: .milliseconds(15))
            }
            XCTAssertTrue(mirrorAboveDuplicate())
            // 模拟截图工具将已有窗口再次置顶。ID 与层级不变，仍需恢复前后顺序。
            masks[1].orderFrontRegardless()
            CATransaction.flush()
            monitor.expedite()
            for _ in 0..<60 {
                try await Task.sleep(for: .milliseconds(20))
                if mirrorAboveDuplicate() { break }
            }
            XCTAssertTrue(mirrorAboveDuplicate())
            print("NDYoudao same-level mirror order and reordering verified at \(expected)")
        }
        masks[1].orderOut(nil)
        monitor.expedite()
        for _ in 0..<60 {
            if last.coverLevel == nil { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard last.selecting == [family], canvas.currentLevel == base else {
            throw DeskError("移除重复截图层后，画布未恢复。")
        }
        XCTAssertNil(last.duplicateID)
        masks[0].orderOut(nil)
        for _ in 0..<60 {
            if last == .idle { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard last == .idle, canvas.positioned else { throw DeskError("退出模拟选区后未恢复。") }
        XCTAssertTrue(monitor.preferQuietRecovery(frontmost: nil, now: uptime))
        XCTAssertFalse(monitor.preferQuietRecovery(frontmost: nil, now: uptime + 2))
        print("NDOverlay \(family.rawValue) simulated duplicate → single → idle ✓, clipboard change count unchanged = \(NSPasteboard.general.changeCount == pasteboardChange)")
    }
}
#endif
