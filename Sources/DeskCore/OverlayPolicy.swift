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
    public let ownerPID: Int32
    public let windowID: CGWindowID

    public init(family: Companion, frame: CGRect, level: Int, alpha: CGFloat = 1,
                ownerPID: Int32 = 0, windowID: CGWindowID = 0) {
        self.family = family
        self.frame = frame
        self.level = level
        self.alpha = alpha
        self.ownerPID = ownerPID
        self.windowID = windowID
    }

    public func covers(_ display: CGRect) -> Bool {
        guard display.width > 0, display.height > 0, alpha > 0.001 else { return false }
        let overlap = frame.intersection(display)
        return !overlap.isEmpty && overlap.width >= display.width * 0.92 &&
            overlap.height >= display.height * 0.88
    }

    fileprivate func matchesYoudaoMask(on screen: CGRect) -> Bool {
        // 仅放行有道独立的、逐屏匹配的最高层选区。一个横跨双屏的大窗口不满足条件。
        guard family == .youdao, ownerPID > 0, windowID != 0, alpha > 0.001,
              level == OverlayPolicy.maximumLevel, covers(screen) else { return false }
        return abs(frame.minX - screen.minX) <= 2 && abs(frame.minY - screen.minY) <= 2 &&
               abs(frame.maxX - screen.maxX) <= 2 && abs(frame.maxY - screen.maxY) <= 2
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
    public static let maximumLevel = Int(CGWindowLevelForKey(.maximumWindow))
    public let selecting: Set<Companion>
    public let coverLevel: Int?
    /// 有道已在最高应用层，必须在同层排序。只保存物理屏副本的 ID，不保存屏幕内容。
    public let duplicateID: CGWindowID?
    public static let idle = OverlayPolicy(selecting: [], coverLevel: nil)

    private init(selecting: Set<Companion>, coverLevel: Int?, duplicateID: CGWindowID? = nil) {
        self.selecting = selecting
        self.coverLevel = coverLevel
        self.duplicateID = duplicateID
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
        // 有道 11.3.30 实测在两块屏上各放一个 kCGMaximumWindowLevel 选区。
        // 不对最高层加一。仅当同一进程、两个不同窗口、各自与一块屏对齐时允许同层置前。
        if virtual == [.youdao], physical.count == 1, physical[.youdao] == maximumLevel,
           desktop.intersection(panel).isEmpty,
           let duplicate = items.first(where: { $0.matchesYoudaoMask(on: panel) }),
           items.contains(where: { $0.matchesYoudaoMask(on: desktop) &&
               $0.ownerPID == duplicate.ownerPID && $0.windowID != duplicate.windowID }) {
            return OverlayPolicy(selecting: [.youdao], coverLevel: maximumLevel,
                                 duplicateID: duplicate.windowID)
        }
        // 普通配对遮罩沿用原有的层级上限，保留微信截图的处理方式。
        // 两个工具恰好同时出现时，不能为了一个应用的重复遮罩盖住另一个应用的独立操作面板。
        let paired = Set(physical.keys).isSubset(of: virtual) ? physical.values.max() : nil
        let level: Int?
        if let paired, paired >= normalLevel, paired < ceiling {
            level = paired + 1
        } else { level = nil }
        return OverlayPolicy(selecting: virtual.union(physical.keys), coverLevel: level)
    }
}
