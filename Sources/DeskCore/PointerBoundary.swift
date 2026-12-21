import CoreGraphics
import Foundation

/// 输入决策不依赖 WindowServer，方便在 XCTest 中验证拖拽和误点的边界情况。
public struct PointerBoundary {
    public enum Kind { case move, drag, down, up, scroll }
    public enum Action: Equatable {
        case pass
        case suppress
        case returnTo(CGPoint, forward: Bool)
    }

    public let rect: CGRect
    public private(set) var lastValid: CGPoint
    private var blockedButtons = Set<Int64>()

    public init(rect: CGRect, initial: CGPoint) {
        self.rect = rect
        lastValid = DesktopGeometry.clamp(initial, to: rect)
    }

    public mutating func handle(_ kind: Kind, at point: CGPoint, button: Int64) -> Action {
        if kind == .down { blockedButtons.remove(button) }
        if kind == .up && blockedButtons.remove(button) != nil { return .suppress }
        if kind == .drag && blockedButtons.contains(button) { return .suppress }
        if rect.contains(point) {
            lastValid = point
            return .pass
        }

        // 越界按下不能误点边缘控件，对应的拖动和抬起一并忽略。
        // 若拖拽是在主屏内开始的，仍须投递抬起，避免原应用卡在按下状态。
        if kind == .down { blockedButtons.insert(button) }
        if kind == .move || kind == .drag { lastValid = DesktopGeometry.clamp(point, to: rect) }
        return .returnTo(lastValid, forward: kind != .down && kind != .scroll)
    }
}
