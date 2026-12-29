import AppKit
import ApplicationServices
import os
#if SWIFT_PACKAGE
import DeskCore
#endif

/// 主屏切换不会保证所有旧窗口自动迁移。只检查仍落在内置屏的可见普通窗口。
/// AX 调用可能被其他应用阻塞，始终留在后台，并限制单次 IPC 时间。
final class WindowGatherer: @unchecked Sendable {
    private struct State { var stopped = false; var busy = false }
    private struct Candidate {
        let frame: CGRect
        let rule: CompanionWindow.Migration
        let bundle: String?
        let ownerName: String?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "local.NotchDesk.gather", qos: .userInitiated)
    private let layout: ActiveLayout
    private let overlays: OverlayMonitor

    init(_ layout: ActiveLayout, overlays: OverlayMonitor) {
        self.layout = layout
        self.overlays = overlays
    }

    func schedule() {
        let granted = state.withLock { value in
            guard !value.stopped && !value.busy else { return false }
            value.busy = true
            return true
        }
        guard granted else { return }
        queue.async { [self] in
            defer { state.withLock { $0.busy = false } }
            autoreleasepool { gather() }
        }
    }

    func stop() { state.withLock { $0.stopped = true } }

    /// 将当前前台应用的主窗口下移至物理刘海下方（仅在标题栏被刘海遮挡时移动）。
    @discardableResult func nudgeFrontmostBelowNotch() -> Bool {
        guard let notch = layout.notch,
              let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != getpid() else { return false }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let focused = read(app, kAXFocusedWindowAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
        let win = unsafeBitCast(focused, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(win, 0.2)
        guard read(win, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
              (read(win, kAXMinimizedAttribute) as? Bool) != true,
              (read(win, "AXFullScreen") as? Bool) != true,
              let frame = axFrame(win),
              var target = notch.clearedOrigin(for: frame, desktop: layout.desktop) else { return false }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(win, kAXPositionAttribute as CFString, &settable) == .success,
              settable.boolValue,
              let value = AXValueCreate(.cgPoint, &target) else { return false }
        return AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, value) == .success
    }

    private var canMove: Bool {
        !state.withLock { $0.stopped } && overlays.policy.selecting.isEmpty &&
        !CGEventSource.buttonState(.combinedSessionState, button: .left) &&
        !CGEventSource.buttonState(.combinedSessionState, button: .right) &&
        CGMainDisplayID() == layout.desktopID && CGDisplayBounds(layout.panelID) == layout.panel
    }

    /// 快速元数据扫描：判断是否有普通窗口或 Quick Look / 预览面板仍留在被覆盖的物理屏上。
    /// 无命中时完全不发起 AX IPC，方便在 400 ms 心跳中及时救回按空格打开的预览窗口。
    func hasCandidateOnPanel() -> Bool {
        guard canMove,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return false }
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != getpid(),
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let dict = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  DesktopGeometry.migratedOrigin(of: frame, panel: layout.panel,
                                                 desktop: layout.desktop) != nil else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let ownerName = info[kCGWindowOwnerName as String] as? String
            let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            guard PreviewPanelPolicy.shouldInspectWindow(bundle: bundle, ownerName: ownerName,
                                                         layer: layer, alpha: alpha, frame: frame) else { continue }
            if let family = overlays.family(of: pid) {
                if CompanionWindow(family: family, frame: frame, level: layer, alpha: alpha)
                    .migration(on: layout.panel) == .skip { continue }
            }
            return true
        }
        return false
    }

    private func gather() {
        guard canMove,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else { return }
        var candidates = [pid_t: [Candidate]]()
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != getpid(),
                  let layer = info[kCGWindowLayer as String] as? Int,
                  let dict = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  DesktopGeometry.migratedOrigin(of: frame, panel: layout.panel,
                                                 desktop: layout.desktop) != nil else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let ownerName = info[kCGWindowOwnerName as String] as? String
            let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            guard PreviewPanelPolicy.shouldInspectWindow(bundle: bundle, ownerName: ownerName,
                                                         layer: layer, alpha: alpha, frame: frame) else { continue }
            let rule: CompanionWindow.Migration
            if let family = overlays.family(of: pid) {
                rule = CompanionWindow(family: family, frame: frame, level: layer, alpha: alpha).migration(on: layout.panel)
                if rule == .skip { continue }
            } else {
                rule = .standard
            }
            candidates[pid, default: []].append(Candidate(frame: frame, rule: rule, bundle: bundle, ownerName: ownerName))
        }
        for (pid, frames) in candidates {
            guard canMove else { return }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.12)
            guard let windows = read(app, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            for win in windows {
                guard canMove else { return }
                AXUIElementSetMessagingTimeout(win, 0.12)
                guard (read(win, kAXRoleAttribute) as? String) == kAXWindowRole,
                      (read(win, kAXMinimizedAttribute) as? Bool) != true,
                      (read(win, "AXFullScreen") as? Bool) != true,
                      let frame = axFrame(win),
                      let candidate = frames.first(where: { corresponds(frame, $0.frame) }) else { continue }
                let subrole = read(win, kAXSubroleAttribute) as? String
                let isCompanion = overlays.family(of: pid) != nil
                if isCompanion {
                    guard subrole == kAXStandardWindowSubrole else { continue }
                } else {
                    guard PreviewPanelPolicy.allowsSubrole(subrole, bundle: candidate.bundle,
                                                           ownerName: candidate.ownerName) else { continue }
                }
                guard candidate.rule == .standard || hasWindowControls(win),
                      var point = DesktopGeometry.migratedOrigin(of: frame, panel: layout.panel,
                                                                  desktop: layout.desktop) else { continue }
                var settable = DarwinBoolean(false)
                guard AXUIElementIsAttributeSettable(win, kAXPositionAttribute as CFString,
                                                     &settable) == .success, settable.boolValue,
                      let value = AXValueCreate(.cgPoint, &point),
                      axFrame(win) == frame, canMove else { continue }
                // AX 和 Quartz 使用同一坐标系。保留局部位置、窗口大小、焦点和原生窗口状态。
                _ = AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, value)
            }
        }
    }

    private func hasWindowControls(_ window: AXUIElement) -> Bool {
        // 不获取聊天标题或正文。普通窗口应有关闭按钮和最小化或缩放按钮。
        read(window, kAXCloseButtonAttribute) != nil &&
            (read(window, kAXMinimizeButtonAttribute) != nil || read(window, kAXZoomButtonAttribute) != nil)
    }

    private func corresponds(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 3 && abs(a.minY - b.minY) < 3 &&
        abs(a.width - b.width) < 5 && abs(a.height - b.height) < 5
    }

    private func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, key as CFString, &value)
        return result == .success ? value : nil
    }

    private func axFrame(_ element: AXUIElement) -> CGRect? {
        var point = CGPoint.zero
        var size = CGSize.zero
        guard let p = read(element, kAXPositionAttribute), let s = read(element, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &point),
              AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }
}
