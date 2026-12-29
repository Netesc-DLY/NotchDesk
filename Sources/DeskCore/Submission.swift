import Foundation

/// 仅包含调度状态，所有调用由外部短临界区保护。GPU 完成与显示器扫描是两件事。
/// 当一帧已经编码完毕，不能继续等待数个刷新周期后的呈现通知才允许下一帧进入。
public struct Submission<Frame> {
    public struct Job {
        public let frame: Frame
        public let sequence: UInt64
    }

    public enum Action: Equatable { case none, open, draw, retry }
    private var last: Job?
    private var ready = false
    private var scheduled = false
    private var closed = false
    private var dirty = false
    private var attempts = 0
    private var sequence: UInt64 = 0
    public private(set) var encoding = 0
    public private(set) var firstPresented = false
    public private(set) var health = FrameHealth()
    public var isClosed: Bool { closed }

    public init() {}

    public mutating func submit(_ frame: Frame, at now: TimeInterval) -> Action {
        guard !closed else { return .none }
        health.submit(at: now)
        sequence = health.submitted
        last = Job(frame: frame, sequence: sequence)
        dirty = true
        attempts = 0
        return schedule()
    }

    private mutating func schedule() -> Action {
        guard !closed, !scheduled, dirty, encoding < 2 else { return .none }
        scheduled = true
        return ready ? .draw : .open
    }

    public mutating func opened() -> Action {
        guard !closed, scheduled, !ready else { return .none }
        ready = true
        return .draw
    }

    public mutating func takeWhenDrawableReady() -> Job? {
        guard ready, !closed, scheduled, dirty, encoding < 2, let last else { return nil }
        scheduled = false
        dirty = false
        encoding += 1
        return last
    }

    public mutating func gpuCompleted() -> Action {
        guard !closed, encoding > 0 else { return .none }
        encoding -= 1
        return schedule()
    }

    public mutating func didPresent(_ id: UInt64, at now: TimeInterval, valid: Bool) -> Action {
        guard !closed else { return .none }
        if valid {
            firstPresented = true
            health.present(at: now, sequence: id)
            if id == sequence { last = nil }
        } else if id == sequence, !dirty, last != nil, attempts < 3 {
            // 静止桌面不一定会再产生帧。仅补交被跳过的最后一帧，绝不补交旧画面。
            attempts += 1
            dirty = true
            return schedule() == .draw ? .retry : .none
        } else if firstPresented, id == sequence, attempts >= 3 {
            // 首帧已确认上屏后，低延迟/ProMotion 下偶发 presentedTime == 0 且重试耗尽，
            // 说明 GPU/合成器已完成该帧但未给出扫描时间戳，确认链路存活而不误停会话。
            health.acknowledgeDelivery(at: now, sequence: id)
            last = nil
        }
        return .none
    }

    public mutating func motion(at now: TimeInterval) { health.motion(at: now) }
    public mutating func streamIdle(at now: TimeInterval) { health.streamIdle(at: now) }
    public mutating func close() {
        closed = true
        last = nil
        dirty = false
        scheduled = false
        encoding = 0
    }
}
