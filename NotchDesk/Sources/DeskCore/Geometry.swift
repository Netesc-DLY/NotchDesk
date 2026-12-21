import CoreGraphics
import Foundation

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
