import Foundation

/// 自动模式在硬件支持时保留 120 Hz 虚拟桌面，按需调整采集间隔，不重排屏幕。
public enum RefreshChoice: Int, CaseIterable, Sendable {
    case automatic = 0
    case high = 120
    case standard = 60

    public func mode(maxFPS: Int) -> Int {
        self == .standard || maxFPS < 120 ? 60 : 120
    }

    public func capture(mode: Int, powerSaving: Bool) -> Int {
        if self == .standard || mode <= 60 { return 60 }
        return self == .automatic && powerSaving ? 60 : 120
    }
}

public enum ColorSpaceChoice: Int, CaseIterable, Sendable {
    case displayP3 = 0
    case sRGB = 1
}

public struct DesktopOptions: Equatable, Sendable {
    public static let allowedSpacerPaddings = [0, 12, 20, 32]

    public var refresh: RefreshChoice
    public var lowLatency: Bool
    public var gatherWindows: Bool
    public var colorSpace: ColorSpaceChoice
    public var notchGuide: Bool
    public var notchSpacer: Bool
    public var spacerPadding: Int

    public init(refresh: RefreshChoice = .automatic,
                lowLatency: Bool = true,
                gatherWindows: Bool = true,
                colorSpace: ColorSpaceChoice = .displayP3,
                notchGuide: Bool = true,
                notchSpacer: Bool = true,
                spacerPadding: Int = 20) {
        self.refresh = refresh
        self.lowLatency = lowLatency
        self.gatherWindows = gatherWindows
        self.colorSpace = colorSpace
        self.notchGuide = notchGuide
        self.notchSpacer = notchSpacer
        self.spacerPadding = Self.allowedSpacerPaddings.contains(spacerPadding) ? spacerPadding : 20
    }

    private static let key = "NotchDesk.displayOptions.v1"

    public static func read(_ defaults: UserDefaults) -> DesktopOptions {
        let fields = defaults.dictionary(forKey: key) ?? [:]
        let rawPadding = fields["spacerPadding"] as? Int ?? 20
        return DesktopOptions(
            refresh: RefreshChoice(rawValue: fields["refresh"] as? Int ?? 0) ?? .automatic,
            lowLatency: fields["lowLatency"] as? Bool ?? true,
            gatherWindows: fields["gatherWindows"] as? Bool ?? true,
            colorSpace: ColorSpaceChoice(rawValue: fields["colorSpace"] as? Int ?? 0) ?? .displayP3,
            notchGuide: fields["notchGuide"] as? Bool ?? true,
            notchSpacer: fields["notchSpacer"] as? Bool ?? true,
            spacerPadding: allowedSpacerPaddings.contains(rawPadding) ? rawPadding : 20
        )
    }

    public func save(_ defaults: UserDefaults) {
        // 只保存显示偏好。运行、授权、桌面布局以及试用状态都不会在下次启动时恢复。
        defaults.set([
            "refresh": refresh.rawValue,
            "lowLatency": lowLatency,
            "gatherWindows": gatherWindows,
            "colorSpace": colorSpace.rawValue,
            "notchGuide": notchGuide,
            "notchSpacer": notchSpacer,
            "spacerPadding": Self.allowedSpacerPaddings.contains(spacerPadding) ? spacerPadding : 20
        ], forKey: Self.key)
    }
}

public struct TrialWindow: Equatable, Sendable {
    private var deadline: TimeInterval?
    public init() {}

    public mutating func start(at now: TimeInterval) { deadline = now + 15 }
    public var running: Bool { deadline != nil }

    public func remaining(at now: TimeInterval) -> Int? {
        deadline.map { max(0, min(15, Int(ceil($0 - now)))) }
    }

    public mutating func keep(at now: TimeInterval) -> Bool {
        guard let deadline, now < deadline else { return false }
        self.deadline = nil
        return true
    }

    public mutating func clear() { deadline = nil }
}

/// 控制一条流的速率请求。后台异步更新期间只保留最新目标，失败后限频重试。
public struct RateControl: Sendable {
    public private(set) var applied: Int
    public private(set) var updating: Int?
    public private(set) var failed = false
    private var retryAt: TimeInterval = 0

    public init(initial: Int) { applied = initial }

    public mutating func request(_ rate: Int, at now: TimeInterval) -> Bool {
        guard updating == nil else { return false }
        if rate == applied { failed = false; retryAt = 0; return false }
        guard now >= retryAt else { return false }
        updating = rate
        return true
    }

    public mutating func finish(_ rate: Int, success: Bool, at now: TimeInterval) {
        guard updating == rate else { return }
        updating = nil
        failed = !success
        if success { applied = rate; retryAt = 0 }
        else { retryAt = now + 30 }
    }
}
