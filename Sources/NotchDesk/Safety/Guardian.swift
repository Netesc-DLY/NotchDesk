import AppKit
import Carbon
import Darwin
#if SWIFT_PACKAGE
import DeskCore
import DisplayBridge
#endif

private enum Pulse {
    static let ready: UInt8 = 82        // R
    static let conflict: UInt8 = 88     // X
    static let alive: UInt8 = 80        // P
    static let done: UInt8 = 68         // D

    static func nonBlocking(_ fd: Int32) -> Bool {
        let current = fcntl(fd, F_GETFL)
        return current != -1 && fcntl(fd, F_SETFL, current | O_NONBLOCK) != -1
    }

    static func writeByte(_ byte: UInt8, to fd: Int32) -> Bool {
        var value = byte
        return Darwin.write(fd, &value, 1) == 1
    }

    /// false 表示管道已关闭，EAGAIN 表示暂时没有数据。
    static func drain(_ fd: Int32, handle: (UInt8) -> Void) -> Bool {
        var byte: UInt8 = 0
        while true {
            let count = Darwin.read(fd, &byte, 1)
            if count == 1 { handle(byte); continue }
            if count == -1 && errno == EINTR { continue }
            return count == -1 && (errno == EAGAIN || errno == EWOULDBLOCK)
        }
    }
}

/// 主应用和子进程双向发送心跳。主线程必须亲自应答，不能由后台定时器替它报平安。
@MainActor
final class GuardianLink {
    private var child: Process?
    private let down = Pipe()
    private let up = Pipe()
    private var heartbeat: DispatchSourceTimer?
    private var lastReply = uptime
    private(set) var ready = false

    func start(selfCheck: Bool = false, onFailure: @escaping (String) -> Void) throws {
        guard let executable = Bundle.main.executableURL else {
            throw DeskError("找不到 NotchDesk 可执行文件。")
        }
        signal(SIGPIPE, SIG_IGN)
        let process = Process()
        process.executableURL = executable
        process.arguments = [selfCheck ? "--guardian-self-check" : "--guardian"]
        process.standardInput = down
        process.standardOutput = up
        // Xcode 的测试宿主环境不能传给子进程。守护进程不加载插件，也不依赖 PATH。
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        guard Pulse.nonBlocking(down.fileHandleForWriting.fileDescriptor),
              Pulse.nonBlocking(up.fileHandleForReading.fileDescriptor) else {
            throw DeskError("无法建立守护进程的心跳管道。")
        }
        try process.run()
        child = process
        lastReply = uptime
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(250), leeway: .milliseconds(25))
        timer.setEventHandler { [weak self] in
            guard let self, self.child != nil else { return }
            var conflict = false
            let connected = Pulse.drain(self.up.fileHandleForReading.fileDescriptor) { value in
                if value == Pulse.ready { self.ready = true }
                if value == Pulse.conflict { conflict = true }
                if value == Pulse.alive || value == Pulse.ready { self.lastReply = uptime }
            }
            if conflict {
                onFailure("紧急快捷键 ⌃⌥⌘Q 已被占用或注册失败，已取消启动。")
            } else if !connected || uptime - self.lastReply > 4 ||
                        !Pulse.writeByte(Pulse.alive, to: self.down.fileHandleForWriting.fileDescriptor) {
                onFailure("紧急退出守护进程没有响应，已停止镜像。")
            }
        }
        heartbeat = timer
        timer.resume()
    }

    func waitForRegistration() async throws {
        for _ in 0..<100 {
            try Task.checkCancellation()
            if ready { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw DeskError("全局紧急退出快捷键注册超时。")
    }

    func stop() {
        heartbeat?.cancel()
        heartbeat = nil
        guard child != nil else { return }
        _ = Pulse.writeByte(Pulse.done, to: down.fileHandleForWriting.fileDescriptor)
        try? down.fileHandleForWriting.close()
        try? up.fileHandleForReading.close()
        child = nil
        ready = false
    }
}

/// 同一可执行文件的独立模式。只注册指定组合键，不采集键盘内容。
/// parent 从内核获取，不接受命令行传入的进程号。
final class GuardianProcess {
    private let parent = getppid()
    private var clock = WatchdogClock(now: uptime)
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let signature: OSType = 0x4E444751 // NDGQ
    private var timer: DispatchSourceTimer?
    private var activity: NSObjectProtocol?

    @MainActor func run(selfCheck: Bool) -> Never {
        guard NDIsOwnParent(parent), Pulse.nonBlocking(STDIN_FILENO),
              Pulse.nonBlocking(STDOUT_FILENO) else { exit(64) }
        signal(SIGPIPE, SIG_IGN)
        signal(SIGTERM, SIG_DFL)
        signal(SIGINT, SIG_DFL)
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard registerHotKey() else {
            _ = Pulse.writeByte(Pulse.conflict, to: STDOUT_FILENO)
            exit(69)
        }
        // 防止后台守护进程被 App Nap 长时间节流，同时保留系统自动睡眠。
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep],
                                                        reason: "NotchDesk 紧急退出与心跳")
        guard Pulse.writeByte(Pulse.ready, to: STDOUT_FILENO) else { finish() }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(200), leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
        if selfCheck {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1100)) { [weak self] in
                self?.testLocalHandler()
            }
        }
        withExtendedLifetime(self) { app.run() }
        finish()
    }

    /// 自检只向本守护进程的 Carbon 目标发送内部事件，不向系统投递按键。
    private func testLocalHandler() {
        var raw: EventRef?
        guard CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed),
                          GetCurrentEventTime(), EventAttributes(0), &raw) == noErr, let raw else { return }
        defer { ReleaseEvent(raw) }
        var id = EventHotKeyID(signature: signature, id: 1)
        guard SetEventParameter(raw, EventParamName(kEventParamDirectObject),
                                EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size,
                                &id) == noErr else { return }
        _ = SendEventToEventTarget(raw, GetApplicationEventTarget())
    }

    private func registerHotKey() -> Bool {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<GuardianProcess>.fromOpaque(context).takeUnretainedValue()
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard result == noErr, id.signature == owner.signature, id.id == 1 else {
                return OSStatus(eventNotHandledErr)
            }
            owner.act(emergency: true)
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr else { return false }
        let mods = UInt32(controlKey | optionKey | cmdKey)
        let id = EventHotKeyID(signature: signature, id: 1)
        return RegisterEventHotKey(UInt32(kVK_ANSI_Q), mods, id,
                                   GetApplicationEventTarget(), 0, &key) == noErr
    }

    private func tick() {
        guard getppid() == parent else { finish() }
        let connected = Pulse.drain(STDIN_FILENO) { byte in
            if byte == Pulse.done { finish() }
            if byte == Pulse.alive { clock.beat(at: uptime) }
        }
        guard connected, Pulse.writeByte(Pulse.alive, to: STDOUT_FILENO) else { finish() }
        act(emergency: false)
    }

    private func act(emergency: Bool) {
        let action = clock.check(at: uptime, emergency: emergency)
        guard action != .none else { return }
        guard NDIsOwnParent(parent) else { finish() }
        switch action {
        case .requestExit:
            // 主进程的 DispatchSourceSignal 执行有序恢复。无响应才走系统进程回收。
            if kill(parent, SIGTERM) != 0 { finish() }
        case .forceExit:
            _ = kill(parent, SIGKILL)
            finish()
        case .none: break
        }
    }

    private func finish() -> Never {
        timer?.cancel()
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        exit(0)
    }
}
