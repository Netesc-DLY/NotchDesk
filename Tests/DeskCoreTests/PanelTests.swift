import AppKit
import SwiftUI
import XCTest
@testable import NotchDesk

final class PanelTests: XCTestCase {
    @MainActor func testSleepSessionSwitchAndCancellation() {
        let center = NotificationCenter()
        let observer = Lifetime(center: center, numbers: [])
        var stopped = 0
        observer.observe(quit: { XCTFail("休眠不应强制退出应用") }, suspend: { stopped += 1 })
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willPowerOffNotification] {
            center.post(name: name, object: nil)
        }
        XCTAssertEqual(stopped, 4)
        observer.cancel()
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        XCTAssertEqual(stopped, 4)
    }

    @MainActor func testCannotStartWithoutBothPermissionsAndValidPanel() {
        let model = PanelModel()
        model.supports120 = true
        XCTAssertEqual(model.hz, 120)
        XCTAssertFalse(model.unlocked)
        model.allowedScreen = true
        XCTAssertFalse(model.unlocked)
        model.allowedAX = true
        XCTAssertFalse(model.unlocked)
        model.canStart = true
        XCTAssertTrue(model.unlocked)
        model.progress = "准备中"
        XCTAssertFalse(model.unlocked)
    }

    #if !SWIFT_PACKAGE
    @MainActor func testSetupRendersLightAndDarkWithoutOrderingWindow() throws {
        for dark in [false, true] {
            let model = PanelModel()
            model.hardware = "1512 × 982 点  ·  3024 × 1964 像素"
            model.canStart = true
            model.supports120 = true
            model.corners = CornerLayout(actions: [.topLeft: 2, .bottomLeft: 4, .bottomRight: 14])
            model.allowedAX = dark
            model.allowedScreen = dark
            if dark {
                model.warning = "虚拟主屏顶部仍保留 24 点。请在“系统设置 → 控制中心”将“自动隐藏和显示菜单栏”设为“始终”，移开顶部光标后重试。"
            }
            let host = NSHostingView(rootView: ControlPanel(model: model))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .titled, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            XCTAssertEqual(size.width, 566, accuracy: 1)
            XCTAssertGreaterThan(size.height, 400)
            XCTAssertLessThan(size.height, 740)
            XCTAssertFalse(window.isVisible)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let image = NSImage(size: size)
            image.addRepresentation(bitmap)
            let snapshot = XCTAttachment(image: image)
            snapshot.name = dark ? "Setup-dark" : "Setup-light"
            snapshot.lifetime = .keepAlways
            add(snapshot)
            window.close()
        }
    }
    #endif
}
