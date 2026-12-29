import Foundation

/// 仅保存单调时钟数值。每帧常数时间更新，打开菜单时才计算最近两秒的帧率和分位数。
public struct FrameMeter: Sendable {
    public struct Reading: Sendable {
        public let inputFPS: Double
        public let outputFPS: Double
        public let medianMS: Double
        public let p95MS: Double
        public let samples: Int
        public let coalesced: Int

        public var isIdle: Bool { inputFPS == 0 && outputFPS == 0 }
    }

    private struct Ring: Sendable {
        var values = Array(repeating: -Double.infinity, count: 512)
        var next = 0

        mutating func put(_ value: Double) {
            values[next] = value
            next = (next + 1) % values.count
        }
    }

    private var began: TimeInterval?
    private var received = Ring()
    private var delivered = Ring()
    private var latency = Ring()

    public init() {}

    public mutating func input(at time: TimeInterval) {
        if began == nil { began = time }
        received.put(time)
    }

    public mutating func display(received start: TimeInterval, at time: TimeInterval) {
        guard time > 0 else { return }
        delivered.put(time)
        latency.put(time >= start ? (time - start) * 1000 : -1)
    }

    public func reading(at now: TimeInterval) -> Reading {
        let period = max(0.1, min(2, now - (began ?? now)))
        let from = now - period
        let inputCount = received.values.reduce(0) { $0 + ($1 > from && $1 <= now ? 1 : 0) }
        var count = 0
        var delays = [Double]()
        for index in delivered.values.indices {
            let time = delivered.values[index]
            if time > from, time <= now {
                count += 1
                if latency.values[index] >= 0 { delays.append(latency.values[index]) }
            }
        }
        delays.sort()
        let median = delays.isEmpty ? 0 : delays[delays.count / 2]
        let high = delays.isEmpty ? 0 : delays[Int(ceil(Double(delays.count) * 0.95)) - 1]
        return Reading(inputFPS: Double(inputCount) / period, outputFPS: Double(count) / period,
                       medianMS: median, p95MS: high, samples: count,
                       coalesced: max(0, inputCount - count))
    }
}
