import AppKit
import CoreGraphics
#if SWIFT_PACKAGE
import DeskCore
import DisplayBridge
#endif

struct Panel {
    let id: CGDirectDisplayID
    let initial: CGRect
    let format: RetinaSize
    let mm: CGSize
    let pointer: CGPoint
    let maxFPS: Int
    let notch: NotchGeometry?
    let supportsDisplayP3: Bool

    @MainActor static func inspect() throws -> Panel {
        let id = CGMainDisplayID()
        guard id != kCGNullDirectDisplay, CGDisplayIsBuiltin(id) == 1,
              CGDisplayIsActive(id) == 1, CGDisplayIsInMirrorSet(id) == 0,
              try onlineDisplays() == [id], let screen = NSScreen.find(id),
              let mode = CGDisplayCopyDisplayMode(id) else {
            throw DeskError("请仅保留已打开的内置屏，断开外接屏、随航和其他虚拟屏，关闭系统镜像。")
        }
        let bounds = CGDisplayBounds(id)
        guard bounds.origin == .zero, bounds.size == screen.frame.size,
              CGDisplayRotation(id) == 0, screen.backingScaleFactor == 2,
              let format = RetinaSize(points: bounds.size,
                                      pixels: CGSize(width: mode.pixelWidth, height: mode.pixelHeight)) else {
            throw DeskError("请在“显示器”中恢复内置屏的 2× HiDPI 模式（14 英寸默认 1512 × 982）。")
        }
        let size = CGDisplayScreenSize(id)
        let fallback = CGSize(width: format.pixels.width * 25.4 / 254,
                              height: format.pixels.height * 25.4 / 254)
        let notch = Self.detectNotch(on: screen, size: bounds.size)
        return Panel(id: id, initial: bounds, format: format,
                     mm: size.width > 0 && size.height > 0 ? size : fallback,
                     pointer: CGEvent(source: nil)?.location ?? CGPoint(x: bounds.midX, y: bounds.midY),
                     maxFPS: screen.maximumFramesPerSecond,
                     notch: notch,
                     supportsDisplayP3: screen.canRepresent(.p3))
    }

    @MainActor static func detectNotch(on screen: NSScreen, size: CGSize) -> NotchGeometry? {
        guard screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea else { return nil }
        return NotchGeometry(screenSize: size,
                             topInset: screen.safeAreaInsets.top,
                             leftWingWidth: left.width,
                             rightWingWidth: right.width)
    }
}

// Sequoia 上已移除 ID 的 CGDisplayIsOnline 实测可返回 -1。只信任当前枚举的 ID。
func onlineDisplays() throws -> Set<CGDirectDisplayID> {
    var count: UInt32 = 0
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    try checkedCG(CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count), "读取显示器列表")
    return Set(ids.prefix(Int(count)))
}

struct ActiveLayout {
    let desktopID: CGDirectDisplayID
    let panelID: CGDirectDisplayID
    let desktop: CGRect
    let panel: CGRect
    let appKitPanel: CGRect
    let topInset: CGFloat
    var notch: NotchGeometry? = nil
}

enum DockCorners {
    static func read() -> CornerLayout {
        var actions = [DesktopCorner: Int]()
        var modifiers = [DesktopCorner: Int]()
        for corner in DesktopCorner.allCases {
            let key = "wvous-\(corner.rawValue)-corner" as CFString
            let modKey = "wvous-\(corner.rawValue)-modifier" as CFString
            actions[corner] = CFPreferencesCopyAppValue(key, "com.apple.dock" as CFString) as? Int
            if let mod = CFPreferencesCopyAppValue(modKey, "com.apple.dock" as CFString) as? Int {
                modifiers[corner] = mod
            }
        }
        return CornerLayout(actions: actions, modifiers: modifiers)
    }
}

@MainActor
final class DesktopLayout {
    let panel: Panel
    let hz: Int
    private var lease: NDVirtualScreen?
    private var reconfigured = false
    private(set) var corners = CornerLayout(actions: [:])
    private(set) var desktopID = kCGNullDirectDisplay

    init(panel: Panel, hz: Int) {
        self.panel = panel
        self.hz = hz
    }

    func attach(onLoss: @escaping () -> Void) throws {
        guard try onlineDisplays() == [panel.id], CGMainDisplayID() == panel.id else {
            throw DeskError("准备过程中显示器布局发生了变化。")
        }
        let screen = try NDVirtualScreen(points: panel.format.points, pixels: panel.format.pixels,
                                         millimeters: panel.mm, hz: UInt32(hz))
        desktopID = screen.identifier
        lease = screen
        screen.onDisconnect = onLoss
        guard desktopID != panel.id, desktopID != 0 else {
            throw DeskError("系统未分配独立的虚拟显示器。")
        }
    }

    func waitForMode() async throws {
        var attemptedMode = false
        var unmirrored = false
        for iteration in 0..<80 {
            try Task.checkCancellation()
            let id = desktopID
            let connected = try onlineDisplays()
            if connected.contains(id) {
                guard connected == [panel.id, id] else {
                    throw DeskError("准备时检测到其他显示器，请恢复单内置屏。")
                }
                if CGDisplayIsInMirrorSet(id) == 1, !unmirrored {
                    unmirrored = true
                    try arrange(primary: panel.id, secondary: id)
                } else if independent(), modeFits(CGDisplayCopyDisplayMode(id)),
                          let s = NSScreen.find(id), s.backingScaleFactor == 2,
                          s.frame.size == panel.format.points && s.safeAreaInsets.top == 0 {
                    return
                } else if independent(), iteration >= 5, !attemptedMode,
                          !modeFits(CGDisplayCopyDisplayMode(id)) {
                    let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
                    let modes = CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode] ?? []
                    if let mode = modes.first(where: { modeFits($0) }) {
                        attemptedMode = true
                        try commit { config in
                            try checkedCG(CGConfigureDisplayWithDisplayMode(config, id, mode, nil),
                                          "选择 Retina 模式")
                        }
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw DeskError("虚拟屏未就绪，或像素、缩放、刷新率不匹配。请用默认分辨率和 60 Hz 重试。")
    }

    private func modeFits(_ mode: CGDisplayMode?) -> Bool {
        guard let mode else { return false }
        return panel.format.accepts(width: mode.width, height: mode.height,
                                    pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight,
                                    refresh: mode.refreshRate, requested: hz)
    }

    private func independent() -> Bool {
        [desktopID, panel.id].allSatisfy {
            CGDisplayIsActive($0) == 1 && CGDisplayIsInMirrorSet($0) == 0 &&
            CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay
        }
    }

    private func commit(_ configure: (CGDisplayConfigRef) throws -> Void) throws {
        var handle: CGDisplayConfigRef?
        try checkedCG(CGBeginDisplayConfiguration(&handle), "开始显示事务")
        guard let handle else { throw DeskError("缺少显示事务句柄。") }
        do {
            try configure(handle)
        } catch {
            CGCancelDisplayConfiguration(handle)
            throw error
        }
        // 完成函数无论成功与否都会消费 handle。只在本进程生命周期内生效。
        try checkedCG(CGCompleteDisplayConfiguration(handle, .forAppOnly), "提交临时显示布局")
        reconfigured = true
    }

    private func arrange(primary: CGDirectDisplayID, secondary: CGDirectDisplayID,
                         origin: CGPoint? = nil) throws {
        try commit { config in
            for id in [secondary, primary] where CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay {
                try checkedCG(CGConfigureDisplayMirrorOfDisplay(config, id, kCGNullDirectDisplay),
                              "解除系统镜像")
            }
            // Quartz 的上方是负 y。连接与还原期间使用常规右侧排列。
            let offset = origin ?? CGPoint(x: panel.format.points.width, y: 0)
            try checkedCG(CGConfigureDisplayOrigin(config, secondary, Int32(offset.x),
                                                    Int32(offset.y)), "偏移副屏")
            try checkedCG(CGConfigureDisplayOrigin(config, primary, 0, 0), "指定主屏原点")
        }
    }

    func makePrimary() async throws -> ActiveLayout {
        let preference = DockCorners.read()
        corners = preference
        let candidates = preference.candidates(size: panel.format.points)
        for (index, origin) in candidates.enumerated() {
            try Task.checkCancellation()
            guard try onlineDisplays() == [panel.id, desktopID], independent() else {
                throw DeskError("虚拟显示器已断开或进入了系统镜像模式。")
            }
            do {
                try arrange(primary: desktopID, secondary: panel.id, origin: origin)
            } catch {
                if index < candidates.count - 1 { continue }
                throw error
            }
            var stable = 0
            for _ in 0..<16 {
                try await Task.sleep(for: .milliseconds(80))
                try Task.checkCancellation()
                // 重排期间 visibleFrame 可能沿用旧值，等待连续稳定的可用区域。
                guard let current = readLayout(), current.topInset <= 1 else {
                    stable = 0
                    continue
                }
                stable += 1
                if stable >= 3, let main = NSScreen.find(desktopID) {
                    // WindowServer 可能吸附到另一条边，验证实际位置再决定是否换用备用排列。
                    if index < candidates.count - 1,
                       !preference.keepsQuickNote(desktop: current.desktop, panel: current.panel) { break }
                    let reserved = Self.standardTitleInset(on: main)
                    if reserved > 1 {
                        throw DeskError("普通标题栏窗口仍被系统限制在顶部以下 \(Int(reserved)) 点。请检查菜单栏自动隐藏和窗口平铺设置。")
                    }
                    return current
                }
            }
            if let current = readLayout(), current.topInset > 1 {
                throw DeskError("虚拟主屏顶部仍保留 \(Int(current.topInset)) 点。请在“系统设置 → 控制中心”将“自动隐藏和显示菜单栏”设为“始终”，移开顶部光标后重试。")
            }
        }
        throw DeskError("系统未接受虚拟主屏布局，已取消。请退出原生全屏应用后重试。")
    }

    /// 在虚拟屏两侧各探测一个普通 AppKit 标题栏的位置。测试窗口不会显示或抢焦点。
    static func standardTitleInset(on screen: NSScreen) -> CGFloat {
        let frame = screen.frame
        let standard = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .resizable],
                                backing: .buffered, defer: true)
        standard.isReleasedWhenClosed = false
        defer { standard.close() }
        let width = min(440, frame.width / 3)
        return [frame.minX + 40, frame.maxX - width - 40].map { x in
            let proposed = CGRect(x: x, y: frame.maxY - 260, width: width, height: 260)
            let actual = standard.constrainFrameRect(proposed, to: screen)
            return max(0, frame.maxY - actual.maxY)
        }.max() ?? 0
    }

    func readLayout() -> ActiveLayout? {
        guard desktopID != 0, CGMainDisplayID() == desktopID, independent(),
              (try? onlineDisplays()) == [panel.id, desktopID],
              let physical = NSScreen.find(panel.id), let main = NSScreen.find(desktopID),
              main.safeAreaInsets.top == 0, main.backingScaleFactor == 2,
              physical.backingScaleFactor == 2,
              modeFits(CGDisplayCopyDisplayMode(desktopID)) else { return nil }
        let desk = CGDisplayBounds(desktopID)
        let builtIn = CGDisplayBounds(panel.id)
        guard DesktopGeometry.compatible(main: desk, panel: builtIn, expected: panel.format.points),
              main.frame == CGRect(origin: .zero, size: desk.size),
              physical.frame == DesktopGeometry.appKitRect(quartz: builtIn, mainHeight: desk.height)
        else { return nil }
        return ActiveLayout(desktopID: desktopID, panelID: panel.id, desktop: desk, panel: builtIn,
                            appKitPanel: physical.frame,
                            topInset: DesktopGeometry.reservedTop(frame: main.frame, visible: main.visibleFrame),
                            notch: panel.notch)
    }

    /// 不等待抓帧回调。先尝试显式还原主屏，即使事务失败也始终释放显示对象。
    func restore(cursor: CGPoint? = nil) {
        guard let screen = lease else { return }
        screen.onDisconnect = nil
        let id = desktopID
        if id != panel.id, let connected = try? onlineDisplays(),
           connected.contains(panel.id), connected.contains(id),
           reconfigured || CGMainDisplayID() == id {
            do {
                try arrange(primary: panel.id, secondary: id)
            } catch {
                log.error("还原事务失败，将直接注销虚拟屏：\(error.localizedDescription, privacy: .public)")
            }
        }
        screen.invalidate()
        lease = nil
        desktopID = kCGNullDirectDisplay
        reconfigured = false
        if CGDisplayIsActive(panel.id) == 1 {
            let target = DesktopGeometry.map(cursor ?? panel.pointer, from: panel.initial,
                                             to: CGDisplayBounds(panel.id))
            _ = CGWarpMouseCursorPosition(target)
        }
    }
}
