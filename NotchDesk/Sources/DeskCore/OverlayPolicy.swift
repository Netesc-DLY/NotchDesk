import CoreGraphics
import Foundation

/// 按 Bundle ID 识别应用和它自己的辅助进程。绝不根据窗口标题、用户文本或按键推断。
public enum Companion: String, CaseIterable, Sendable {
    case weChat = "微信"
    case youdao = "网易有道翻译"

    public init?(bundle: String?) {
        switch bundle?.lowercased() {
        case "com.tencent.xinwechat", "com.tencent.xinwechat.wechathelper", "com.tencent.flue.wechatappex":
            self = .weChat
        case "com.youdao.youdaodict", "com.youdao.youdaodict.desktophelper":
            self = .youdao
        default: return nil
        }
    }
}

public struct CompanionWindow: Sendable {
    public let family: Companion
    public let frame: CGRect
    public let level: Int
    public let alpha: CGFloat

    public init(family: Companion, frame: CGRect, level: Int, alpha: CGFloat = 1) {
        self.family = family
        self.frame = frame
        self.level = level
        self.alpha = alpha
    }

    public func covers(_ display: CGRect) -> Bool {
        guard display.width > 0, display.height > 0, alpha > 0.001 else { return false }
        let overlap = frame.intersection(display)
        return !overlap.isEmpty && overlap.width >= display.width * 0.92 &&
            overlap.height >= display.height * 0.88
    }

    public enum Migration: Equatable, Sendable {
        case skip, standard, requiresWindowControls
    }

    public func migration(on panel: CGRect) -> Migration {
        // 既不能把全屏截图选区当成聊天主窗口，也不要挪动取词按钮、翻译卡片和标注工具条。
        guard level == 0, alpha > 0.001, frame.width >= 260, frame.height >= 150 else { return .skip }
        if family == .youdao && frame.width < 720 && frame.height < 480 { return .skip }
        // 最大化的普通窗口和零层级的无边框选区可能同样大。仅在 AX 能确认窗口按钮时移动。
        return covers(panel) ? .requiresWindowControls : .standard
    }
}

public struct OverlayPolicy: Equatable, Sendable {
    public let selecting: Set<Companion>
    public let coverLevel: Int?
    public static let idle = OverlayPolicy(selecting: [], coverLevel: nil)

    private init(selecting: Set<Companion>, coverLevel: Int?) {
        self.selecting = selecting
        self.coverLevel = coverLevel
    }

    public static func evaluate(_ items: [CompanionWindow], desktop: CGRect, panel: CGRect,
                                normalLevel: Int, ceiling: Int) -> OverlayPolicy {
        var virtual = Set<Companion>()
        var physical = [Companion: Int]()
        for item in items where item.level > 0 {
            if item.covers(desktop) { virtual.insert(item.family) }
            if item.covers(panel) {
                physical[item.family] = max(item.level, physical[item.family] ?? 0)
            }
        }
        // 只有同一工具在两块显示器均建立遮罩，才抬高自己的画布，避免盖掉唯一一份工具 UI。
        // 不修改对方窗口，绝不提升到超过限定上界的系统层级。
        // 两个工具恰好同时出现时，不能为了一个应用的重复遮罩盖住另一个应用的独立操作面板。
        let paired = Set(physical.keys).isSubset(of: virtual) ? physical.values.max() : nil
        let level: Int?
        if let paired, paired >= normalLevel, paired < ceiling {
            level = paired + 1
        } else { level = nil }
        return OverlayPolicy(selecting: virtual.union(physical.keys), coverLevel: level)
    }
}
