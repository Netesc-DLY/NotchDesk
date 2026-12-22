import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let lifetime = Lifetime()
    private let session = DesktopSession()
    private let model = PanelModel(defaults: .standard)
    private var tray: NSStatusItem?
    private var setup: NSWindow?
    private var trialPanel: TrialPanel?
    private var prior: NSRunningApplication?
    private var trialSession = false
    private var exiting = false
    private var statusLine = "尚未启动"
    private var observers: [NSObjectProtocol] = []
    private var timer: DispatchSourceTimer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        prior = NSWorkspace.shared.frontmostApplication
        lifetime.observe(quit: { [weak self] in self?.quit() }, suspend: { [weak self] in
            guard let self, self.session.busy else { return }
            self.session.stop(report: false)
            self.showPaused("休眠或切换用户时已恢复内置屏。需要时可以继续。")
        })
        tray = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        model.start = { [weak self] trial in self?.launchDesktop(trial: trial) }
        model.cancel = { [weak self] in self?.stop() }
        model.quit = { [weak self] in self?.quit() }
        model.keep = { [weak self] in self?.keepRunning() }
        model.pause = { [weak self] in self?.pauseForCapture() }
        model.resume = { [weak self] in self?.resumeAfterCapture() }
        session.status = { [weak self] state in self?.update(state) }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.session.processListChanged() }
            })
        }
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.session.applicationChanged() }
            })
        }
        rebuildMenu()
        showSetup()
    }

    private func showPaused(_ message: String) {
        dismissTrialPanel()
        setup?.orderOut(nil)
        model.live = nil
        model.paused = message
        model.pausedTrial = trialSession
        model.warning = nil
        model.progress = nil
        statusLine = "已暂停 · 内置屏原生桌面"
        refreshTimer()
        rebuildMenu()
    }

    private func update(_ status: DesktopSession.Status) {
        guard !exiting else { return }
        dismissTrialPanel()
        switch status {
        case .preparing(let step):
            model.warning = nil
            model.note = nil
            model.paused = nil
            model.pausedTrial = false
            model.progress = step
            statusLine = step
        case let .live(hz, topInset, trial):
            statusLine = "\(trial ? "试运行" : "全局桌面") · \(hz) Hz · 顶部预留 \(topInset) 点"
            setup?.orderOut(nil)
            model.progress = nil
            if let corners = session.activeCorners { model.corners = corners }
            model.live = session.snapshot
            if trial, let remaining = model.live?.remaining,
               let frame = NSScreen.find(CGMainDisplayID())?.visibleFrame {
                let prompt = TrialPanel(visibleFrame: frame, remaining: remaining,
                                        keep: { [weak self] in self?.keepRunning() },
                                        restore: { [weak self] in self?.stop() })
                trialPanel = prompt
                prompt.orderFrontRegardless()
            }
            if NSApp.isActive, let prior, !prior.isTerminated, prior.processIdentifier != getpid() {
                NSApp.yieldActivation(to: prior)
                _ = prior.activate(options: [])
            }
        case .pausedForTool:
            showPaused("镜像已暂停。可使用原生截图或翻译，完成后再恢复。")
            return
        case let .finished(message, problem):
            model.live = nil
            model.progress = nil
            model.paused = nil
            model.pausedTrial = false
            model.warning = problem ? message : nil
            model.note = problem ? nil : message
            statusLine = "未运行"
            showSetup()
        }
        resizeSetup()
        refreshTimer()
        rebuildMenu()
    }

    // 试运行才在菜单栏倒计时。持续运行且面板隐藏时，完全撤销界面刷新计时器。
    private func refreshTimer() {
        timer?.cancel()
        timer = nil
        tray?.button?.title = ""
        guard let data = model.live, data.remaining != nil ||
              (setup?.isVisible == true && setup?.isMiniaturized != true) else { return }
        updateTrayCountdown(data)
        let clock = DispatchSource.makeTimerSource(queue: .main)
        clock.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1), leeway: .milliseconds(40))
        clock.setEventHandler { [weak self] in
            guard let self, let data = self.session.snapshot else { return }
            if self.setup?.isVisible == true, self.setup?.isMiniaturized != true { self.model.live = data }
            self.updateTrayCountdown(data)
        }
        timer = clock
        clock.resume()
    }

    private func updateTrayCountdown(_ data: DesktopReadout) {
        guard let remaining = data.remaining else { return }
        trialPanel?.update(remaining)
        let text = " \(remaining)s"
        if tray?.button?.title != text { tray?.button?.title = text }
    }

    private func dismissTrialPanel() {
        trialPanel?.close()
        trialPanel = nil
    }

    private func rebuildMenu() {
        guard let tray else { return }
        let live = model.live != nil
        let icon = NSImage(systemSymbolName: live ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle",
                           accessibilityDescription: "NotchDesk")
        icon?.isTemplate = true
        tray.button?.image = icon
        tray.button?.toolTip = "NotchDesk · \(statusLine)"
        let menu = StatusMenu(model: model, status: statusLine) { [weak self] in self?.showSetup() }
        menu.delegate = self
        tray.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if let current = session.snapshot { (menu as? StatusMenu)?.refresh(current) }
    }

    @objc private func showSetup() {
        guard !exiting else { return }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() {
            prior = front
        }
        if let data = session.snapshot { model.live = data }
        else if !session.busy { model.refresh() }
        if setup == nil {
            let view = NSHostingView(rootView: ControlPanel(model: model))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                                  styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "NotchDesk"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.contentView = view
            window.delegate = self
            setup = window
        }
        guard let window = setup else { return }
        resizeSetup()
        // 切屏后的面板必须出现在当前主屏。NSWindow.center() 可能仍以被覆盖的旧屏为准。
        if (!window.isVisible || window.screen?.quartzID != CGMainDisplayID()),
           let frame = NSScreen.find(CGMainDisplayID())?.visibleFrame {
            window.setFrameOrigin(CGPoint(x: floor(frame.midX - window.frame.width / 2),
                                          y: floor(frame.midY - window.frame.height / 2)))
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        refreshTimer()
    }

    private func resizeSetup() {
        guard let window = setup, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        if size.height > 0 && size != content.frame.size { window.setContentSize(size) }
    }

    @objc private func stop() { session.stop() }

    private func launchDesktop(trial: Bool) {
        guard !session.busy, model.unlocked else { return }
        trialSession = trial
        session.start(hz: model.hz, trial: trial, options: model.options)
    }

    @objc private func keepRunning() {
        guard session.keepRunning(), let current = session.snapshot else { return }
        dismissTrialPanel()
        trialSession = false
        model.live = current
        statusLine = "全局桌面 · \(current.hz) Hz · 顶部预留 \(current.reserved) 点"
        refreshTimer()
        resizeSetup()
        rebuildMenu()
    }

    @objc private func pauseForCapture() { session.pauseForTool() }

    @objc private func resumeAfterCapture() {
        guard model.paused != nil, !session.busy else { return }
        model.refresh()
        guard model.unlocked else { showSetup(); return }
        launchDesktop(trial: trialSession)
    }

    @objc private func quit() {
        guard !exiting else { return }
        exiting = true
        dismissTrialPanel()
        session.stop(report: false, quitting: true)
        NSApp.terminate(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        exiting = true
        dismissTrialPanel()
        session.stop(report: false, quitting: true)
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.cancel()
        session.stop(report: false, quitting: true)
        lifetime.cancel()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        if let tray { NSStatusBar.system.removeStatusItem(tray) }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if !session.busy, setup?.isVisible == true { model.refresh(); resizeSetup() }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if session.busy { session.screenChanged() }
        else if setup?.isVisible == true { model.refresh(); resizeSetup() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSetup()
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if session.busy, model.live == nil { stop(); return false }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.refreshTimer() }
    }
    func windowDidMiniaturize(_ notification: Notification) { refreshTimer() }
    func windowDidDeminiaturize(_ notification: Notification) { refreshTimer() }
}
