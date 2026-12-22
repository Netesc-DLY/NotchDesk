import AppKit
import CoreGraphics
#if SWIFT_PACKAGE
import DeskCore
#endif

/// 仅在用户自己停留在已配置的快速备忘录角时确认系统浮窗。只用窗口元数据。
/// 不发送按键、不触发备忘录、不读取笔记或标题，不在事件监视器内作 IPC。
@MainActor
final class QuickNoteCheck {
    enum Result: Equatable {
        case seen(DesktopCorner)
        case unknown(DesktopCorner)
    }

    private let desktop: CGRect
    private let corners: [DesktopCorner]
    private let inspect: @Sendable (DesktopCorner, CGRect) async -> Bool
    private var hovering: DesktopCorner?
    private var attempt = 0
    private var pending: Task<Void, Never>?
    private(set) var result: Result?

    init(desktop: CGRect, preferences: CornerLayout,
         inspect: @escaping @Sendable (DesktopCorner, CGRect) async -> Bool = { corner, desktop in
             QuickNoteCheck.findPreview(corner, in: desktop)
         }) {
        self.desktop = desktop
        self.corners = DesktopCorner.allCases.filter { preferences.actions[$0] == 14 }
        self.inspect = inspect
    }

    // 复用现有 400 ms 健康检查。每次停留最多检查三次，离开或停止时取消未完成的检查。
    func sample(_ point: CGPoint?) {
        let corner = point.flatMap { location in
            corners.first {
                let edge = $0.point(in: desktop)
                return desktop.contains(location) && abs(location.x - edge.x) <= 2 &&
                       abs(location.y - edge.y) <= 2
            }
        }
        if hovering != corner {
            pending?.cancel()
            pending = nil
            hovering = corner
            attempt = 0
        }
        guard let corner, pending == nil, attempt < 3, result != .seen(corner) else { return }
        attempt += 1
        pending = Task { @MainActor [weak self, inspect, desktop] in
            let found = await inspect(corner, desktop)
            guard let self, !Task.isCancelled, self.hovering == corner else { return }
            self.pending = nil
            if found { self.result = .seen(corner) }
            else if self.attempt == 3 { self.result = .unknown(corner) }
        }
    }

    private nonisolated static func findPreview(_ corner: DesktopCorner, in desktop: CGRect) -> Bool {
        guard !Task.isCancelled,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                       kCGNullWindowID) as? [[String: Any]] else { return false }
        return windows.contains { info in
            guard let level = info[kCGWindowLayer as String] as? Int, level > 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0.001,
                  matches(frame, at: corner, in: desktop) else { return false }
            return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.LinkedNotesUIService"
        }
    }

    nonisolated static func matches(_ frame: CGRect, at corner: DesktopCorner, in desktop: CGRect) -> Bool {
        // Sequoia 的缩略窗实测为 254 × 254 点。预留尺寸和阴影差异，排除另一块屏的同名浮窗。
        let anchor = corner.point(in: desktop)
        let edge = corner.point(in: frame)
        return (48...512).contains(frame.width) && (48...512).contains(frame.height) &&
               abs(edge.x - anchor.x) <= 12 && abs(edge.y - anchor.y) <= 12 &&
               desktop.contains(CGPoint(x: frame.midX, y: frame.midY))
    }
}
