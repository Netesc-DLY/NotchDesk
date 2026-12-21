import Foundation

/// 守护进程用单调时钟。紧急退出后迟到的心跳不能取消退出。
public struct WatchdogClock {
    public enum Action: Equatable { case none, requestExit, forceExit }
    private var lastPulse: TimeInterval
    private var requested: TimeInterval?
    private let timeout: TimeInterval
    private let grace: TimeInterval

    public init(now: TimeInterval, timeout: TimeInterval = 5, grace: TimeInterval = 2) {
        lastPulse = now
        self.timeout = timeout
        self.grace = grace
    }

    public mutating func beat(at now: TimeInterval) {
        if requested == nil { lastPulse = now }
    }

    public mutating func check(at now: TimeInterval, emergency: Bool = false) -> Action {
        if let requested {
            return now - requested >= grace ? .forceExit : .none
        }
        guard emergency || now - lastPulse >= timeout else { return .none }
        requested = now
        return .requestExit
    }
}

/// 限制每次激活的生存期。失效的异步回调不能终止下一轮桌面。
public struct SessionState {
    public enum Phase: Equatable { case idle, preparing, running, restoring }
    public private(set) var phase = Phase.idle
    public private(set) var generation: UInt64 = 0

    public init() {}

    public mutating func begin() -> UInt64? {
        guard phase == .idle else { return nil }
        generation &+= 1
        phase = .preparing
        return generation
    }

    public func accepts(_ ticket: UInt64) -> Bool {
        ticket == generation && (phase == .preparing || phase == .running)
    }

    @discardableResult public mutating func activate(_ ticket: UInt64) -> Bool {
        guard accepts(ticket), phase == .preparing else { return false }
        phase = .running
        return true
    }

    @discardableResult public mutating func beginRecovery() -> Bool {
        guard accepts(generation) else { return false }
        phase = .restoring
        return true
    }

    public mutating func finishRecovery() {
        if phase == .restoring { phase = .idle }
    }
}

/// 仅在收到新内容、或光标持续移动却无新画面时计时。静态桌面可以一直 idle。
public struct FrameHealth {
    private var pendingSince: TimeInterval?
    private var movingSince: TimeInterval?
    private var lastMotion: TimeInterval?
    private var lastPresented: TimeInterval?
    private var lastSequence: UInt64 = 0
    public private(set) var submitted: UInt64 = 0
    public private(set) var presented: UInt64 = 0

    public init() {}

    public mutating func submit(at now: TimeInterval) {
        submitted &+= 1
        if pendingSince == nil { pendingSince = now }
    }

    public mutating func present(at now: TimeInterval, sequence: UInt64? = nil) {
        presented &+= 1
        lastPresented = now
        // 旧 drawable 的回调不能清掉更新一帧的超时保护。
        lastSequence = max(lastSequence, sequence ?? submitted)
        pendingSince = lastSequence < submitted ? now : nil
        movingSince = nil
    }

    public mutating func motion(at now: TimeInterval) {
        if movingSince == nil || now - (lastMotion ?? now) > 0.8 { movingSince = now }
        lastMotion = now
    }

    public func stalled(at now: TimeInterval) -> Bool {
        if let pendingSince, now - pendingSince > 2.5 { return true }
        if let movingSince, let lastMotion, now - lastMotion < 0.8, now - movingSince > 4,
           now - (lastPresented ?? movingSince) > 4 { return true }
        return false
    }
}
