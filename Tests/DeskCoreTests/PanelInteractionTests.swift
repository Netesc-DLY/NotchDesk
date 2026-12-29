#if !SWIFT_PACKAGE
import AppKit
import SwiftUI
import XCTest
@testable import NotchDesk

/// 局部指针只在隐藏的 NSHostingView 内做命中测试和控件动作，不发送全局事件。
/// 外设、权限与系统动作由固定输入和回调代替。整个测试没有 DesktopSession。
@MainActor
private final class LocalPointer {
    let host: NSHostingView<ControlPanel>
    let window: NSWindow
    private(set) var point = CGPoint.zero

    init(_ model: PanelModel, dark: Bool = false) {
        host = NSHostingView(rootView: ControlPanel(model: model))
        window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
    }

    func settle() async throws {
        try await Task.sleep(for: .milliseconds(45))
        host.layoutSubtreeIfNeeded()
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertEqual(host.bounds.width, 566, accuracy: 1)
        XCTAssertLessThan(host.bounds.height, 840)
        _ = try render()
    }

    func render() throws -> NSImage {
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = NSImage(size: host.bounds.size)
        image.addRepresentation(bitmap)
        return image
    }

    func frame(_ control: NSControl) -> CGRect { control.convert(control.bounds, to: host) }

    func controls<C: NSControl>(_ kind: C.Type) -> [C] {
        func scan(_ view: NSView) -> [C] {
            guard !view.isHidden, view.alphaValue > 0 else { return [] }
            if let control = view as? C { return [control] }
            return view.subviews.flatMap(scan)
        }
        return scan(host).sorted {
            let a = frame($0)
            let b = frame($1)
            return abs(a.midY - b.midY) < 2 ? a.midX < b.midX : a.midY < b.midY
        }
    }

    var bottom: [NSButton] {
        controls(NSButton.self).filter { frame($0).midY > host.bounds.maxY - 55 }
    }

    func press(_ control: NSControl, segment: Int? = nil) throws {
        let rect = frame(control)
        point = CGPoint(x: rect.midX, y: rect.midY)
        if let segment, let selector = control as? NSSegmentedControl {
            point.x = rect.minX + (CGFloat(segment) + 0.5) * rect.width / CGFloat(selector.segmentCount)
        }
        XCTAssertTrue(host.bounds.contains(point))
        XCTAssertTrue(control.window === window)
        XCTAssertFalse(window.isVisible)
        guard control.isEnabled else { return }
        let hit = try XCTUnwrap(host.hitTest(host.convert(point, to: host.superview)))
        guard hit === control || hit.isDescendant(of: control) || control.isDescendant(of: hit) else {
            XCTFail("控件中心被遮挡 \(type(of: control)) \(point) 命中 \(type(of: hit))")
            return
        }
        if let toggle = control as? NSSwitch { toggle.state = toggle.state == .on ? .off : .on }
        if let segment, let picker = control as? NSSegmentedControl { picker.selectedSegment = segment }
        if let button = control as? NSButton {
            button.performClick(nil)
            return
        }
        XCTAssertTrue(control.sendAction(control.action, to: control.target))
    }
}

final class PanelInteractionTests: XCTestCase {
    @MainActor private func fixture(_ defaults: UserDefaults? = nil) -> PanelModel {
        let panel = PanelModel(defaults: defaults)
        panel.hardware = "1512 × 982 点   ·   3024 × 1964 像素"
        panel.canStart = true
        panel.supports120 = true
        panel.allowedScreen = true
        panel.allowedAX = true
        panel.corners = CornerLayout(actions: [.topLeft: 2, .bottomLeft: 4, .bottomRight: 14])
        return panel
    }

    private func sample(_ seconds: Int? = nil) -> DesktopReadout {
        DesktopReadout(hz: 120, limit: 120, failedRateChange: false,
                       elapsed: seconds == nil ? 4526 : 15 - (seconds ?? 0), remaining: seconds,
                       input: 119, output: 117.5, median: 8.7, p95: 18.9, tool: nil, reserved: 0,
                       physical: CGRect(x: 1512, y: -982, width: 1512, height: 982),
                       desktop: CGRect(x: 0, y: 0, width: 1512, height: 982))
    }

    @MainActor private func attach(_ pointer: LocalPointer, name: String) throws {
        let capture = XCTAttachment(image: try pointer.render())
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }

    @MainActor func testRelaunchPreservesActualPickerAndSwitchSelections() async throws {
        let suite = "local.NotchDeskPanelTests.\(UUID().uuidString)"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let pointer = LocalPointer(fixture(prefs))
        defer { pointer.window.close() }
        try await pointer.settle()
        let picker = try XCTUnwrap(pointer.controls(NSSegmentedControl.self).first)
        XCTAssertEqual(picker.segmentCount, 3)
        XCTAssertEqual(picker.selectedSegment, 0)
        let switches = pointer.controls(NSSwitch.self)
        XCTAssertEqual(switches.count, 4)
        XCTAssertTrue(switches.allSatisfy { $0.state == .on })
        try pointer.press(picker, segment: 2)
        try await pointer.settle()
        for toggle in pointer.controls(NSSwitch.self) {
            try pointer.press(toggle)
            try await pointer.settle()
        }
        let reopened = LocalPointer(fixture(prefs))
        defer { reopened.window.close() }
        try await reopened.settle()
        XCTAssertEqual(reopened.controls(NSSegmentedControl.self).first?.selectedSegment, 2)
        XCTAssertEqual(reopened.controls(NSSwitch.self).map(\.state), [.off, .off, .off, .off])
    }

    @MainActor func testNoAccessBlocksLaunchAndStartupCanBeCancelled() async throws {
        let panel = fixture()
        panel.allowedAX = false
        var actions = [String]()
        panel.quit = { actions.append("quit") }
        panel.cancel = { actions.append("cancel") }
        panel.start = { actions.append($0 ? "trial" : "start") }
        let pointer = LocalPointer(panel)
        defer { pointer.window.close() }
        try await pointer.settle()
        XCTAssertEqual(pointer.bottom.map(\.isEnabled), [true, false, false])
        try pointer.press(XCTUnwrap(pointer.bottom.last))
        XCTAssertTrue(actions.isEmpty)
        panel.allowedAX = true
        try await pointer.settle()
        XCTAssertEqual(pointer.bottom.map(\.isEnabled), [true, true, true])
        try pointer.press(XCTUnwrap(pointer.bottom.dropFirst().first))
        try pointer.press(XCTUnwrap(pointer.bottom.last))
        panel.progress = "正在核对权限与显示模式"
        try await pointer.settle()
        XCTAssertTrue(pointer.controls(NSSwitch.self).allSatisfy { !$0.isEnabled })
        XCTAssertEqual(pointer.controls(NSSegmentedControl.self).first?.isEnabled, false)
        XCTAssertEqual(pointer.bottom.count, 2)
        try pointer.press(XCTUnwrap(pointer.bottom.last))
        try pointer.press(XCTUnwrap(pointer.bottom.first))
        XCTAssertEqual(actions, ["trial", "start", "cancel", "quit"])
    }

    @MainActor func testTrialCanBeKeptPausedAndStoppedOnDashboard() async throws {
        let panel = fixture()
        var actions = [String]()
        panel.keep = { actions.append("keep") }
        panel.pause = { actions.append("pause") }
        panel.cancel = { actions.append("stop") }
        panel.live = sample(9)
        let pointer = LocalPointer(panel, dark: true)
        defer { pointer.window.close() }
        try await pointer.settle()
        try attach(pointer, name: "Trial-dark")
        XCTAssertEqual(pointer.bottom.count, 2)
        XCTAssertEqual(pointer.controls(NSButton.self).count, 3)
        try pointer.press(XCTUnwrap(pointer.controls(NSButton.self).first))
        panel.live = sample()
        try await pointer.settle()
        try attach(pointer, name: "Running-dark")
        XCTAssertEqual(pointer.controls(NSButton.self).count, 2)
        try pointer.press(XCTUnwrap(pointer.bottom.first))
        try pointer.press(XCTUnwrap(pointer.bottom.last))
        XCTAssertEqual(actions, ["keep", "pause", "stop"])
        panel.live = sample(0)
        try await pointer.settle()
        let expired = try XCTUnwrap(pointer.controls(NSButton.self).first)
        XCTAssertFalse(expired.isEnabled)
        try pointer.press(expired)
        XCTAssertEqual(actions, ["keep", "pause", "stop"])
    }

    @MainActor func testPausedTrialAndRegularResumeUseDifferentButtons() async throws {
        let panel = fixture()
        panel.paused = "已暂停。"
        panel.pausedTrial = true
        var actions = [String]()
        panel.start = { actions.append($0 ? "trial" : "start") }
        panel.resume = { actions.append("resume") }
        let pointer = LocalPointer(panel)
        defer { pointer.window.close() }
        try await pointer.settle()
        for trial in [true, false] {
            panel.pausedTrial = trial
            try await pointer.settle()
            try pointer.press(XCTUnwrap(pointer.bottom.dropFirst().first))
            try pointer.press(XCTUnwrap(pointer.bottom.last))
        }
        XCTAssertEqual(actions, ["resume", "start", "trial", "resume"])
    }

    @MainActor func testSixtyHertzOnlyShowsRealSelectionWithoutLosingHighPreference() async throws {
        let panel = fixture()
        panel.selectedRefresh = .high
        panel.supports120 = false
        let pointer = LocalPointer(panel)
        defer { pointer.window.close() }
        try await pointer.settle()
        let picker = try XCTUnwrap(pointer.controls(NSSegmentedControl.self).first)
        XCTAssertFalse(picker.isEnabled)
        XCTAssertEqual(picker.selectedSegment, 2)
        panel.supports120 = true
        try await pointer.settle()
        XCTAssertEqual(pointer.controls(NSSegmentedControl.self).first?.selectedSegment, 1)
    }

    @MainActor func testTrialStripHasReachableFirstClickControlsButCannotStealFocus() async throws {
        let available = CGRect(x: 0, y: 68, width: 1512, height: 914)
        var actions = [String]()
        let window = TrialPanel(visibleFrame: available, remaining: 15, keep: { actions.append("keep") },
                                restore: { actions.append("restore") })
        defer { window.close() }
        XCTAssertTrue(available.contains(window.frame))
        XCTAssertEqual(window.frame.midX, available.midX, accuracy: 1)
        XCTAssertTrue(window.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(window.canBecomeMain)
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(window.isVisible)
        let view = try XCTUnwrap(window.contentView)
        try await Task.sleep(for: .milliseconds(40))
        view.layoutSubtreeIfNeeded()
        let stack = try XCTUnwrap(view.subviews.compactMap { $0 as? NSStackView }.first)
        XCTAssertEqual(stack.views.count, 4)
        let label = try XCTUnwrap(stack.views.compactMap { $0 as? NSTextField }.first)
        XCTAssertGreaterThanOrEqual(label.bounds.width + 1, label.intrinsicContentSize.width)
        XCTAssertTrue(label.stringValue.contains("15"))
        let buttons = stack.views.compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.map(\.title), ["立即恢复", "继续使用"])
        for button in buttons {
            XCTAssertTrue(view.bounds.contains(button.convert(button.bounds, to: view)))
            XCTAssertTrue(button.acceptsFirstMouse(for: nil))
            XCTAssertTrue(button.keyEquivalent.isEmpty)
        }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        let shot = XCTAttachment(image: image)
        shot.name = "Trial-strip"
        shot.lifetime = .keepAlways
        add(shot)
        let keep = try XCTUnwrap(buttons.last)
        keep.performClick(nil)
        window.update(1)
        XCTAssertTrue(label.stringValue.contains("1 秒"))
        window.update(0)
        XCTAssertFalse(keep.isEnabled)
        keep.performClick(nil)
        try XCTUnwrap(buttons.first).performClick(nil)
        XCTAssertEqual(actions, ["keep", "restore"])
        XCTAssertFalse(window.isVisible)
    }

    @MainActor func testMenuActionsFromIdleThroughTrialPauseResumeAndStop() throws {
        let model = fixture()
        var responses = [String]()
        model.keep = { responses.append("keep") }
        model.pause = { responses.append("pause") }
        model.resume = { responses.append("resume") }
        model.cancel = { responses.append("stop") }
        model.quit = { responses.append("quit") }
        func makeMenu() -> StatusMenu {
            let menu = StatusMenu(model: model, status: "当前状态") { responses.append("panel") }
            XCTAssertTrue(menu.items.allSatisfy { $0.keyEquivalent.isEmpty })
            XCTAssertFalse(menu.items[0].isEnabled)
            XCTAssertNil(menu.supermenu)
            return menu
        }
        func choose(_ title: String, in menu: NSMenu) throws {
            let item = try XCTUnwrap(menu.item(withTitle: title))
            XCTAssertTrue(item.isEnabled)
            XCTAssertTrue(item.target === menu)
            menu.performActionForItem(at: menu.index(of: item))
        }
        var menu = makeMenu()
        try choose("打开 NotchDesk…", in: menu)
        XCTAssertNil(menu.item(withTitle: "恢复全局桌面"))
        model.progress = "正在启动"
        menu = makeMenu()
        try choose("取消并恢复", in: menu)
        XCTAssertNil(menu.item(withTitle: "打开运行面板…"))
        model.progress = nil
        model.live = sample(9)
        menu = makeMenu()
        XCTAssertFalse(menu.items[1].isEnabled)
        XCTAssertTrue(menu.items[1].title.contains("fps"))
        try choose("继续使用，不再倒计时", in: menu)
        menu.refresh(sample(0))
        XCTAssertEqual(menu.item(withTitle: "继续使用，不再倒计时")?.isEnabled, false)
        model.live = sample()
        menu = makeMenu()
        XCTAssertNil(menu.item(withTitle: "继续使用，不再倒计时"))
        try choose("打开运行面板…", in: menu)
        try choose("暂停镜像，使用原生截图或翻译", in: menu)
        model.live = nil
        model.paused = "暂停"
        model.pausedTrial = false
        try choose("恢复全局桌面", in: makeMenu())
        model.pausedTrial = true
        try choose("重新试运行 15 秒", in: makeMenu())
        model.paused = nil
        model.live = sample()
        menu = makeMenu()
        try choose("停止并恢复内置屏", in: menu)
        try choose("退出并恢复    ⌃⌥⌘Q", in: menu)
        XCTAssertEqual(responses, ["panel", "stop", "keep", "panel", "pause", "resume", "resume", "stop", "quit"])
    }
}
#endif
