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

    private var canMove: Bool {
        !state.withLock { $0.stopped } && overlays.policy.selecting.isEmpty &&
        !CGEventSource.buttonState(.combinedSessionState, button: .left) &&
        !CGEventSource.buttonState(.combinedSessionState, button: .right) &&
        CGMainDisplayID() == layout.desktopID && CGDisplayBounds(layout.panelID) == layout.panel
    }

    private func gather() {
        guard canMove,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else { return }
        var candidates = [pid_t: [Candidate]]()
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != getpid(),
                  info[kCGWindowLayer as String] as? Int == 0,
                  let dict = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  DesktopGeometry.migratedOrigin(of: frame, panel: layout.panel,
                                                 desktop: layout.desktop) != nil else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            guard alpha > 0.001 else { continue }
            let rule = overlays.family(of: pid).map {
                CompanionWindow(family: $0, frame: frame, level: 0, alpha: alpha).migration(on: layout.panel)
            } ?? .standard
            if rule == .skip { continue }
            candidates[pid, default: []].append(Candidate(frame: frame, rule: rule))
        }
        for (pid, frames) in candidates {
            guard canMove else { return }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.12)
            guard let windows = read(app, kAXWindowsAttribute) as? [AXUIElement] else { continue }
            for win in windows {
                guard canMove else { return }
                AXUIElementSetMessagingTimeout(win, 0.12)
                guard read(win, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                      (read(win, kAXMinimizedAttribute) as? Bool) != true,
                      (read(win, "AXFullScreen") as? Bool) != true,
                      let frame = axFrame(win),
                      let candidate = frames.first(where: { corresponds(frame, $0.frame) }),
                      candidate.rule == .standard || hasWindowControls(win),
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
