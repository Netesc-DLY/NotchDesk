import CoreGraphics
import Foundation

/// Dock 触发角使用主屏的四个外角。将不可见的副屏接在空闲角，避免吞掉用户的触发角。
public enum DesktopCorner: String, CaseIterable, Hashable, Sendable {
    case topRight = "tr", topLeft = "tl", bottomLeft = "bl", bottomRight = "br"

    public var right: Bool { self == .topRight || self == .bottomRight }
    public var bottom: Bool { self == .bottomLeft || self == .bottomRight }

    public func point(in rect: CGRect) -> CGPoint {
        CGPoint(x: right ? rect.maxX : rect.minX, y: bottom ? rect.maxY : rect.minY)
    }
}

public struct CornerLayout: Sendable {
    public let actions: [DesktopCorner: Int]
    public let modifiers: [DesktopCorner: Int]
    public init(actions: [DesktopCorner: Int], modifiers: [DesktopCorner: Int] = [:]) {
        self.actions = actions
        self.modifiers = modifiers
    }

    /// Dock 未显式写入右下角偏好时，macOS 默认为快速备忘录（14）。只读偏好，绝不改写 Dock 设置。
    public func effectiveAction(for corner: DesktopCorner) -> Int {
        actions[corner] ?? (corner == .bottomRight ? 14 : 0)
    }

    public func requiresModifier(for corner: DesktopCorner) -> Bool {
        (modifiers[corner] ?? 0) != 0
    }

    public var quickNoteCorners: [DesktopCorner] {
        DesktopCorner.allCases.filter { effectiveAction(for: $0) == 14 }
    }

    private func cost(of corner: DesktopCorner) -> Int {
        let value = effectiveAction(for: corner)
        if value == 14 { return 100 }
        return value > 1 ? 10 : 0
    }

    public var preferred: DesktopCorner {
        DesktopCorner.allCases.min { cost(of: $0) < cost(of: $1) } ?? .topRight
    }

    public func candidates(size: CGSize) -> [CGPoint] {
        let corner = preferred
        let x = corner.right ? size.width : -size.width
        let y = corner.bottom ? size.height : -size.height
        let sides: [(CGPoint, Int)] = [
            (CGPoint(x: -size.width, y: 0), cost(of: .topLeft) + cost(of: .bottomLeft)),
            (CGPoint(x: size.width, y: 0), cost(of: .topRight) + cost(of: .bottomRight)),
            (CGPoint(x: 0, y: -size.height), cost(of: .topLeft) + cost(of: .topRight)),
            (CGPoint(x: 0, y: size.height), cost(of: .bottomLeft) + cost(of: .bottomRight))
        ]
        let edge = sides.filter { $0.1 < 100 }.min { $0.1 < $1.1 }?.0
        // 某些系统只接受有公共边的排列。先尝试 8 点短边，再退到代价较低的一侧。
        return [CGPoint(x: x, y: y), CGPoint(x: x, y: y + (corner.bottom ? -8 : 8)),
                edge ?? CGPoint(x: x + (corner.right ? -64 : 64), y: y)]
    }

    public func blockedCorners(desktop: CGRect, panel: CGRect) -> Set<DesktopCorner> {
        let edge = panel.insetBy(dx: -2, dy: -2)
        return Set(DesktopCorner.allCases.filter { edge.contains($0.point(in: desktop)) })
    }

    public func keepsQuickNote(desktop: CGRect, panel: CGRect) -> Bool {
        !blockedCorners(desktop: desktop, panel: panel).contains { cost(of: $0) == 100 }
    }
}

public struct RetinaSize: Equatable, Sendable {
    public let points: CGSize
    public let pixels: CGSize

    public init?(points: CGSize, pixels: CGSize) {
        guard points.width > 0, points.height > 0,
              points.width.rounded() == points.width, points.height.rounded() == points.height,
              pixels.width == 2 * points.width, pixels.height == 2 * points.height,
              pixels.width <= 16384, pixels.height <= 16384 else { return nil }
        self.points = points
        self.pixels = pixels
    }

    public func accepts(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int,
                        refresh: Double, requested: Int) -> Bool {
        CGSize(width: width, height: height) == points &&
        CGSize(width: pixelWidth, height: pixelHeight) == pixels &&
        (refresh == 0 || abs(refresh - Double(requested)) < 0.8)
    }
}

public enum DesktopGeometry {
    // Quartz 和 AX 都是主屏左上角为原点，单位为点。右侧和下方为开区间。
    // 顶边必须保留 y == 0，否则无法正常唤出菜单栏或将窗口拖到顶部。
    public static func clamp(_ point: CGPoint, to rect: CGRect) -> CGPoint {
        guard point.x.isFinite, point.y.isFinite else {
            return CGPoint(x: rect.midX, y: rect.midY)
        }
        return CGPoint(x: min(max(point.x, rect.minX), max(rect.minX, rect.maxX - 1)),
                       y: min(max(point.y, rect.minY), max(rect.minY, rect.maxY - 1)))
    }

    public static func map(_ point: CGPoint, from source: CGRect, to target: CGRect) -> CGPoint {
        guard source.width > 0, source.height > 0, source.contains(point) else {
            return CGPoint(x: target.midX, y: target.midY)
        }
        if source.size == target.size {
            return clamp(CGPoint(x: point.x - source.minX + target.minX,
                                 y: point.y - source.minY + target.minY), to: target)
        }
        let relativeX = (point.x - source.minX) / source.width
        let relativeY = (point.y - source.minY) / source.height
        return clamp(CGPoint(x: target.minX + relativeX * target.width,
                             y: target.minY + relativeY * target.height), to: target)
    }

    // AppKit 用主屏左下角为原点。仅校对物理画布，真实窗口直接使用 NSScreen.frame。
    public static func appKitRect(quartz rect: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    public static func compatible(main: CGRect, panel: CGRect, expected: CGSize) -> Bool {
        main.origin == .zero && main.size == expected && panel.size == expected &&
        main.intersection(panel).isEmpty
    }

    // 只迁移确实留在被覆盖内置屏的普通窗口。若窗口跨屏但中心已在虚拟屏则不移动。
    public static func migratedOrigin(of window: CGRect, panel: CGRect, desktop: CGRect) -> CGPoint? {
        guard window.width >= 1, window.height >= 1, panel.size == desktop.size,
              panel.contains(CGPoint(x: window.midX, y: window.midY)) else { return nil }
        let x = desktop.minX + window.minX - panel.minX
        let y = desktop.minY + window.minY - panel.minY
        // 超大窗口仍应留下可拖动的标题栏。
        let grabWidth = min(72, window.width, desktop.width)
        return CGPoint(x: min(max(x, desktop.minX + grabWidth - window.width), desktop.maxX - grabWidth),
                       y: min(max(y, desktop.minY), max(desktop.minY, desktop.maxY - 28)))
    }

    public static func reservedTop(frame: CGRect, visible: CGRect) -> CGFloat {
        max(0, frame.maxY - visible.maxY)
    }
}

/// 物理刘海与两侧可用翼区的几何计算（Quartz 坐标系，原点在主屏左上角）。
public struct NotchGeometry: Equatable, Sendable {
    public let screenSize: CGSize
    public let notchRect: CGRect
    public let leftWing: CGRect
    public let rightWing: CGRect

    public var height: CGFloat { notchRect.height }
    public var width: CGFloat { notchRect.width }

    public init?(screenSize: CGSize, topInset: CGFloat, leftWingWidth: CGFloat, rightWingWidth: CGFloat) {
        guard screenSize.width > 0, screenSize.height > 0,
              topInset > 0, topInset < screenSize.height,
              leftWingWidth >= 0, rightWingWidth >= 0 else { return nil }
        let notchWidth = screenSize.width - leftWingWidth - rightWingWidth
        guard notchWidth > 0 else { return nil }
        self.screenSize = screenSize
        self.leftWing = CGRect(x: 0, y: 0, width: leftWingWidth, height: topInset)
        self.notchRect = CGRect(x: leftWingWidth, y: 0, width: notchWidth, height: topInset)
        self.rightWing = CGRect(x: leftWingWidth + notchWidth, y: 0, width: rightWingWidth, height: topInset)
    }

    /// 指针是否进入物理摄像头遮挡区域（可选小幅容差，方便提前显示轮廓提示）。
    public func containsPointer(_ point: CGPoint, desktopOrigin: CGPoint = .zero, margin: CGFloat = 0) -> Bool {
        let local = CGPoint(x: point.x - desktopOrigin.x, y: point.y - desktopOrigin.y)
        return notchRect.insetBy(dx: -margin, dy: -margin).contains(local)
    }

    /// 判断标准窗口的顶部区域是否会被刘海遮挡。
    public func obscuresWindow(_ window: CGRect, desktopOrigin: CGPoint = .zero) -> Bool {
        let local = window.offsetBy(dx: -desktopOrigin.x, dy: -desktopOrigin.y)
        return !local.intersection(notchRect).isEmpty
    }

    /// 计算将窗口避开刘海后的目标位置（Quartz 原点）；若未遮挡或无法移动则返回 nil。
    public func clearedOrigin(for window: CGRect, desktop: CGRect) -> CGPoint? {
        guard obscuresWindow(window, desktopOrigin: desktop.origin) else { return nil }
        let targetY = desktop.minY + height
        guard targetY < desktop.maxY - 28 else { return nil }
        let clampedX = min(max(window.minX, desktop.minX), max(desktop.minX, desktop.maxX - min(window.width, desktop.width)))
        return CGPoint(x: clampedX, y: targetY)
    }

    /// 建议的透明菜单栏隔断条宽度（刘海物理宽度 + 两侧安全边距）。
    public func spacerWidth(padding: CGFloat = 20) -> CGFloat {
        ceil(width + max(0, padding))
    }

    /// 仅基于窗口元数据检测是否有第三方菜单栏图标落入物理刘海盲区。
    public func menuBarOcclusion(items: [MenuBarItemInfo], desktopOrigin: CGPoint = .zero,
                                 spacerWindowID: CGWindowID? = nil) -> MenuBarOcclusion {
        let notchInGlobal = notchRect.offsetBy(dx: desktopOrigin.x, dy: desktopOrigin.y)
        let maxTopY = desktopOrigin.y + height + 6
        var occluded = 0
        var spacerAligned = false
        for item in items where item.layer == 25 && item.alpha > 0.001 &&
            item.frame.width >= 4 && item.frame.height >= 4 &&
            item.frame.width < screenSize.width * 0.5 &&
            item.frame.maxY <= maxTopY && item.frame.minY >= desktopOrigin.y - 2 {
            let overlap = item.frame.intersection(notchInGlobal)
            guard !overlap.isEmpty else { continue }
            if let spacerWindowID, item.windowID == spacerWindowID {
                if overlap.width >= notchInGlobal.width * 0.7 { spacerAligned = true }
                continue
            }
            if overlap.width >= 2 { occluded += 1 }
        }
        return MenuBarOcclusion(occludedCount: occluded, spacerAligned: spacerAligned)
    }
}

public struct MenuBarItemInfo: Equatable, Sendable {
    public let windowID: CGWindowID
    public let ownerPID: Int32
    public let frame: CGRect
    public let layer: Int
    public let alpha: CGFloat

    public init(windowID: CGWindowID, ownerPID: Int32, frame: CGRect, layer: Int, alpha: CGFloat = 1) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.frame = frame
        self.layer = layer
        self.alpha = alpha
    }
}

public struct MenuBarOcclusion: Equatable, Sendable {
    public let occludedCount: Int
    public let spacerAligned: Bool

    public init(occludedCount: Int = 0, spacerAligned: Bool = false) {
        self.occludedCount = occludedCount
        self.spacerAligned = spacerAligned
    }
}
