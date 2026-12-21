import AppKit
import Darwin

/// 退出逻辑只在主线程执行。POSIX 信号处理器本身不能调用 AppKit 或分配 Swift 对象。
@MainActor
final class Lifetime {
    private let center: NotificationCenter
    private let numbers: [Int32]
    private var signals: [DispatchSourceSignal] = []
    private var notifications: [NSObjectProtocol] = []

    init(center: NotificationCenter = NSWorkspace.shared.notificationCenter,
         numbers: [Int32] = [SIGINT, SIGTERM, SIGHUP]) {
        self.center = center
        self.numbers = numbers
    }

    func observe(quit: @escaping () -> Void, suspend: @escaping () -> Void) {
        for number in numbers {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler(handler: quit)
            source.resume()
            signals.append(source)
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willPowerOffNotification] {
            notifications.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { suspend() }
            })
        }
    }

    func cancel() {
        signals.forEach { $0.cancel() }
        signals.removeAll()
        notifications.forEach(center.removeObserver)
        notifications.removeAll()
    }
}
