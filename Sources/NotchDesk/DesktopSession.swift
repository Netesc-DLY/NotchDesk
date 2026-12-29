import AppKit
import ScreenCaptureKit
#if SWIFT_PACKAGE
import DeskCore
import DisplayBridge
#endif

@MainActor
final class DesktopSession {
    enum Status {
        case preparing(String)
        case live(hz: Int, topInset: Int, trial: Bool)
        case pausedForTool
        case pausedForDisplay
        case finished(String, error: Bool)
    }

    private var state = SessionState()
    private var startup: Task<Void, Never>?
    private var timeout: DispatchWorkItem?
    private var stopTrial: DispatchWorkItem?
    private var trialWindow = TrialWindow()
    private var options = DesktopOptions()
    private var activeColorSpace: ColorSpaceChoice = .displayP3
    private var modeHz = 60
    private var rate = RateControl(initial: 60)
    private var rateTask: Task<Void, Never>?
    private var powerObservers: [NSObjectProtocol] = []
    private var runBegan: TimeInterval = 0
    private var startedStream = false
    private var healthTimer: DispatchSourceTimer?
    private var guardian: GuardianLink?
    private var layout: DesktopLayout?
    private var active: ActiveLayout?
    private var capture: DesktopCapture?
    private var canvas: MirrorCanvas?
    private var fence: PointerFence?
    private var gatherer: WindowGatherer?
    private var overlays: OverlayMonitor?
    private var noteCheck: QuickNoteCheck?
    private var menuOcclusion = MenuBarOcclusion()
    var activeCorners: CornerLayout? { layout?.corners }
    var spacerWindowIDProvider: (() -> CGWindowID?)?
    private var activity: NSObjectProtocol?
    private var healthTicks = 0
    private var restoreCheck: DispatchWorkItem?
    var status: ((Status) -> Void)?
    var busy: Bool { state.phase != .idle }

    static var powerSaving: Bool {
        let system = ProcessInfo.processInfo
        return system.isLowPowerModeEnabled || system.thermalState == .serious || system.thermalState == .critical
    }

    var snapshot: DesktopReadout? {
        guard state.phase == .running, let presenter = canvas?.presenter, let active else { return nil }
        let s = presenter.recent
        let now = uptime
        return DesktopReadout(hz: modeHz, limit: rate.applied, failedRateChange: rate.failed,
                              elapsed: max(0, Int(now - runBegan)), remaining: trialWindow.remaining(at: now),
                              input: s.inputFPS, output: s.outputFPS, median: s.medianMS, p95: s.p95MS,
                              tool: overlays?.policy.selecting.first?.rawValue,
                              reserved: Int(active.topInset), physical: active.panel, desktop: active.desktop,
                              noteCheck: noteCheck?.result,
                              colorSpace: activeColorSpace,
                              notch: active.notch,
                              coalesced: s.coalesced,
                              occlusion: menuOcclusion)
    }

    @discardableResult func keepRunning() -> Bool {
        guard state.phase == .running, trialWindow.keep(at: uptime) else { return false }
        // 保留当前虚拟屏、画面流、指针和窗口位置。取消的试用回调还有状态与代次双重校验。
        stopTrial?.cancel()
        stopTrial = nil
        return true
    }

    func start(hz: Int, trial: Bool, options: DesktopOptions) {
        guard let ticket = state.begin() else { return }
        self.options = options
        modeHz = hz
        rate = RateControl(initial: options.refresh.capture(mode: hz, powerSaving: Self.powerSaving))
        restoreCheck?.cancel()
        restoreCheck = nil
        let failed: (String) -> Void = { [weak self] message in
            guard let self, self.state.accepts(ticket) else { return }
            self.stop(message, error: true)
        }
        stage("正在核对权限与显示模式", timeout: 12, ticket: ticket)
        startup = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try self.check(ticket)
                guard Access().ready else { throw DeskError("请先授予录屏和辅助功能权限，然后重新打开 NotchDesk。") }
                guard NDVirtualScreen.isAvailable else { throw DeskError("当前系统缺少所需的虚拟屏私有接口。") }
                let panel = try Panel.inspect()
                guard [60, 120].contains(hz), hz <= panel.maxFPS || hz == 60 else {
                    throw DeskError("内置屏当前不支持 120 Hz，请选择 60 Hz。")
                }
                let pipe = try MetalPipe()
                // 先完成 TCC 检查。任何授权对话框出现时，硬件主屏仍保持不变。
                let known = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                try self.check(ticket)
                guard known.displays.contains(where: { $0.displayID == panel.id }) else {
                    throw DeskError("屏幕录制服务不可用。请检查录屏权限并重开应用。")
                }
                let guardLink = GuardianLink()
                self.guardian = guardLink
                try guardLink.start(onFailure: failed)
                try await guardLink.waitForRegistration()
                try self.check(ticket)
                let pointer = PointerFence(failure: failed)
                self.fence = pointer
                try pointer.install()
                self.activity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiatedAllowingIdleSystemSleep], reason: "NotchDesk 显示桌面")
                self.stage("正在创建 2× 虚拟屏", timeout: 10, ticket: ticket)
                let screens = DesktopLayout(panel: panel, hz: hz)
                self.layout = screens
                try screens.attach { failed("虚拟显示器意外断开。") }
                try await screens.waitForMode()
                try self.check(ticket)

                let colorMode: ColorSpaceChoice = options.colorSpace == .displayP3 && panel.supportsDisplayP3
                    ? .displayP3 : .sRGB
                self.activeColorSpace = colorMode
                let plan = CapturePlan(id: screens.desktopID, format: panel.format, hz: hz, colorSpace: colorMode)
                self.stage("正在验证虚拟屏画面和 GPU", timeout: 8, ticket: ticket)
                try await plan.preflight(on: pipe)
                try self.check(ticket)
                self.stage("正在切换主屏并检查顶部空间", timeout: 5, ticket: ticket)
                let arrangement = try await screens.makePrimary()
                try self.check(ticket)
                self.active = arrangement
                self.stage("正在等待物理屏首帧", timeout: 6, ticket: ticket)
                let filter = try await plan.filter()
                try self.check(ticket)
                let output = try MirrorCanvas(layout: arrangement, pixels: panel.format.pixels,
                                              renderer: pipe, hz: hz, lowLatency: options.lowLatency,
                                              colorSpace: colorMode, notchGuide: options.notchGuide,
                                              failure: failed)
                self.canvas = output
                // 真正收到 drawable 的 presented 回调之后才限制光标。
                output.firstPresented = { [weak self] in
                    self?.finishStartup(ticket: ticket, panel: panel, hz: hz, trial: trial)
                }
                let stream = try DesktopCapture(plan: plan, filter: filter, limit: self.rate.applied,
                                                 frame: { [presenter = output.presenter] in presenter.submit($0) },
                                                 idle: { [presenter = output.presenter] in presenter.noteStreamIdle() },
                                                 failure: { [weak self] reason in
                    guard let self, self.state.accepts(ticket) else { return }
                    self.captureInterrupted(reason)
                })
                self.capture = stream
                try await stream.start()
                try self.check(ticket)
                self.startedStream = true
            } catch {
                // 已经恢复的旧任务即使稍后返回，也不会触碰新一轮资源。
                if !Task.isCancelled { failed(error.localizedDescription) }
            }
        }
    }

    private func check(_ ticket: UInt64) throws {
        try Task.checkCancellation()
        if !state.accepts(ticket) { throw CancellationError() }
    }

    private func stage(_ message: String, timeout seconds: Int, ticket: UInt64) {
        timeout?.cancel()
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.state.accepts(ticket), self.state.phase == .preparing else { return }
            self.stop("\(message)时超时。请检查显示模式和录屏权限。", error: true)
        }
        timeout = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds), execute: deadline)
        status?(.preparing(message))
    }

    private func finishStartup(ticket: UInt64, panel: Panel, hz: Int, trial: Bool) {
        guard state.accepts(ticket), state.phase == .preparing else { return }
        guard let canvas, canvas.positioned, let fence, let active, guardian?.ready == true,
              let current = layout?.readLayout(), current.panel == active.panel else {
            stop("启用鼠标保护前，显示或快捷键状态发生变化。", error: true)
            return
        }
        let point = DesktopGeometry.map(panel.pointer, from: panel.initial, to: active.desktop)
        do {
            try fence.arm(active.desktop, initial: point)
        } catch {
            stop(error.localizedDescription, error: true)
            return
        }
        fence.moved = { [weak canvas] in canvas?.noteMotion() }
        fence.pointerUpdated = { [weak canvas] point in canvas?.updatePointerGuide(at: point) }
        timeout?.cancel()
        timeout = nil
        guard state.activate(ticket) else { return }
        let monitorTools = OverlayMonitor(layout: active, canvasID: canvas.windowID, baseLevel: MirrorCanvas.normalLevel,
                                          ceiling: MirrorCanvas.overlayCeiling) { [weak self] policy in
            guard let self, self.state.accepts(ticket) else { return }
            self.canvas?.applyOverlayPolicy(policy)
            if policy.selecting.isEmpty { self.gatherer?.schedule() }
        }
        overlays = monitorTools
        monitorTools.refreshOwners()
        if let corners = layout?.corners, !corners.quickNoteCorners.isEmpty {
            noteCheck = QuickNoteCheck(desktop: active.desktop, preferences: corners)
        }
        if options.gatherWindows {
            let mover = WindowGatherer(active, overlays: monitorTools)
            gatherer = mover
            mover.schedule()
        }
        observePowerState(ticket: ticket)
        healthTicks = 0
        menuOcclusion = MenuBarOcclusion()
        checkMenuBarOcclusion()
        let monitor = DispatchSource.makeTimerSource(queue: .main)
        monitor.schedule(deadline: .now() + .milliseconds(400),
                         repeating: .milliseconds(400), leeway: .milliseconds(40))
        monitor.setEventHandler { [weak self] in
            guard let self, self.state.accepts(ticket) else { return }
            self.verifyRunning()
        }
        healthTimer = monitor
        monitor.resume()
        runBegan = uptime
        if trial {
            trialWindow.start(at: runBegan)
            let stop = DispatchWorkItem { [weak self] in
                guard let self, self.state.accepts(ticket), self.trialWindow.running else { return }
                let result = self.canvas?.presenter.summary ?? "未收到画面"
                self.stop("已恢复内置屏。\(result)。")
            }
            stopTrial = stop
            DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: stop)
        }
        status?(.live(hz: hz, topInset: Int(active.topInset), trial: trial))
    }

    private func verifyRunning() {
        guard state.phase == .running else { return }
        guard let canvas, canvas.positioned, let active,
              CGMainDisplayID() == active.desktopID,
              CGDisplayBounds(active.panelID) == active.panel,
              CGDisplayBounds(active.desktopID) == active.desktop,
              let point = fence?.checkedPosition() else {
            stop("显示布局或输入状态已改变，镜像已停止。", error: true)
            return
        }
        let health = canvas.health
        if let reason = health.stallReason(at: uptime, pendingLimit: 5.0, motionLimit: 8.0) {
            log.error("画面健康检查超时：reason=\(String(describing: reason), privacy: .public) submitted=\(health.submitted) presented=\(health.presented)")
            switch reason {
            case .pendingFrame:
                captureInterrupted("画面连续 5 秒未能完成送显，已恢复内置屏（可尝试关闭“低延迟显示”或切换至 60 Hz）。")
            case .motionWithoutFrames:
                captureInterrupted("光标持续移动但超过 8 秒未收到画面更新，已恢复内置屏（可尝试重新启动或切换至 60 Hz）。")
            }
            return
        }
        healthTicks += 1
        if let noteCheck {
            let available = overlays?.policy.selecting.isEmpty == true && NSEvent.pressedMouseButtons == 0
            noteCheck.sample(available ? point : nil)
        }
        if healthTicks.isMultiple(of: 5) {
            guard layout?.readLayout() != nil, AXIsProcessTrusted() else {
                stop("显示器配置或辅助功能权限已变化。", error: true)
                return
            }
            adjustCaptureRate()
            checkMenuBarOcclusion()
            gatherer?.schedule()
        } else if let gatherer, gatherer.hasCandidateOnPanel() {
            // 按空格触发的 Quick Look 浮窗若落在被覆盖的物理屏上，立即救回虚拟主屏。
            gatherer.schedule()
        }
    }

    private func checkMenuBarOcclusion() {
        guard let active, let notch = active.notch,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else {
            menuOcclusion = MenuBarOcclusion()
            return
        }
        var items = [MenuBarItemInfo]()
        items.reserveCapacity(list.count)
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 25,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let dict = info[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: dict as CFDictionary) else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            items.append(MenuBarItemInfo(windowID: number, ownerPID: pid, frame: frame, layer: layer, alpha: alpha))
        }
        menuOcclusion = notch.menuBarOcclusion(items: items, desktopOrigin: active.desktop.origin,
                                               spacerWindowID: spacerWindowIDProvider?())
    }

    private func adjustCaptureRate() {
        guard startedStream, let capture, options.refresh == .automatic else { return }
        let target = options.refresh.capture(mode: modeHz, powerSaving: Self.powerSaving)
        guard rate.request(target, at: uptime) else { return }
        let ticket = state.generation
        rateTask = Task { @MainActor [weak self] in
            let success: Bool
            do { try await capture.setCaptureLimit(target); success = true }
            catch { success = false }
            guard let self, !Task.isCancelled, self.state.accepts(ticket), self.capture === capture else { return }
            self.rate.finish(target, success: success, at: uptime)
            self.rateTask = nil
        }
    }

    private func observePowerState(ticket: UInt64) {
        clearPowerObservers()
        let center = NotificationCenter.default
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange,
                     ProcessInfo.thermalStateDidChangeNotification] {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.state.accepts(ticket) else { return }
                    self.adjustCaptureRate()
                }
            }
            powerObservers.append(observer)
        }
    }

    private func clearPowerObservers() {
        let center = NotificationCenter.default
        for observer in powerObservers { center.removeObserver(observer) }
        powerObservers.removeAll()
    }

    func nudgeFrontmostBelowNotch() {
        guard state.phase == .running, let active, active.notch != nil else { return }
        if let mover = gatherer {
            mover.nudgeFrontmostBelowNotch()
        } else if let overlays {
            WindowGatherer(active, overlays: overlays).nudgeFrontmostBelowNotch()
        }
    }

    func screenChanged() {
        guard state.phase == .running else { return }
        if let connected = try? onlineDisplays(), let active,
           connected.count > 2 || !connected.contains(active.panelID) {
            log.notice("检测到外接显示器或拓扑变化，已静默暂停并恢复内置屏。")
            stop(report: false)
            status?(.pausedForDisplay)
            return
        }
        if layout?.readLayout()?.panel != active?.panel {
            stop("检测到显示器重排，已恢复内置屏。", error: true)
        }
    }

    func applicationChanged() {
        guard state.phase == .running else { return }
        // 菜单栏应用可能在镜像运行后才启动。切换应用时也核对工具进程，避免沿用已退出的 PID。
        overlays?.refreshOwners()
        gatherer?.schedule()
    }

    func processListChanged() {
        guard state.phase == .running else { return }
        overlays?.refreshOwners()
    }

    private func captureInterrupted(_ reason: String) {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if state.phase == .running, overlays?.preferQuietRecovery(frontmost: front, now: uptime) == true {
            log.notice("截图或翻译期间镜像暂停，已还原单屏。")
            pauseForTool()
        } else { stop(reason, error: true) }
    }

    func pauseForTool() {
        guard state.phase == .running else { return }
        stop(report: false)
        status?(.pausedForTool)
    }

    /// 通用且幂等的退出路径。任何一步都可被 SIGTERM、休眠或流错误打断。
    func stop(_ message: String = "已恢复内置屏。", error: Bool = false,
              report: Bool = true, quitting: Bool = false) {
        // 拆除虚拟屏前保留指针的局部位置，暂停和退出时不把它送回启动按钮处。
        let cursor = state.phase == .running ? CGEvent(source: nil)?.location : nil
        guard state.beginRecovery() else { return }
        startup?.cancel()
        startup = nil
        timeout?.cancel()
        timeout = nil
        stopTrial?.cancel()
        stopTrial = nil
        trialWindow.clear()
        rateTask?.cancel()
        rateTask = nil
        startedStream = false
        healthTimer?.cancel()
        healthTimer = nil
        clearPowerObservers()

        // 顺序很重要。先释放输入和遮罩，再停止抓帧和还原原点。守护进程最后解除。
        gatherer?.stop()
        gatherer = nil
        noteCheck?.sample(nil)
        noteCheck = nil
        overlays?.close()
        overlays = nil
        fence?.remove()
        fence = nil
        canvas?.close()
        canvas = nil
        capture?.stop()
        capture = nil
        let physical = layout?.panel.id
        let virtual = layout?.desktopID
        layout?.restore(cursor: cursor)
        layout = nil
        active = nil
        menuOcclusion = MenuBarOcclusion()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        guardian?.stop()
        guardian = nil
        state.finishRecovery()

        if !quitting, let physical, let virtual, virtual != 0 {
            let ticket = state.generation
            let verify = DispatchWorkItem { [weak self] in
                guard let self, self.state.phase == .idle, self.state.generation == ticket else { return }
                if (try? onlineDisplays().contains(virtual)) == true ||
                    (CGDisplayIsActive(physical) == 1 && CGMainDisplayID() == virtual) {
                    // 最后一道保险，退出进程使 .forAppOnly 的显示配置失效。
                    log.error("虚拟显示器没有及时注销，退出进程。")
                    NSApp.terminate(nil)
                }
            }
            restoreCheck = verify
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(2), execute: verify)
        }
        if error { log.error("\(message, privacy: .public)") }
        if report { status?(.finished(message, error: error)) }
    }
}
