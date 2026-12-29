import AppKit
import SwiftUI
#if SWIFT_PACKAGE
import DeskCore
#endif

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let lifetime = Lifetime()
    private let session = DesktopSession()
    private let model = PanelModel(defaults: .standard)
    private var tray: NSStatusItem?
    private var spacerItem: NSStatusItem?
    private var spacerHighlightWork: DispatchWorkItem?
    private var spacerHighlighted = false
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
        model.nudgeNotch = { [weak self] in self?.session.nudgeFrontmostBelowNotch() }
        model.highlightSpacer = { [weak self] in self?.toggleSpacerHighlight() }
        model.onOptionsChanged = { [weak self] in self?.syncSpacer() }
        session.spacerWindowIDProvider = { [weak self] in
            guard let num = self?.spacerItem?.button?.window?.windowNumber, num > 0 else { return nil }
            return CGWindowID(num)
        }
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
        syncSpacer()
    }

    private func builtInNotchGeometry() -> NotchGeometry? {
        if let live = model.live?.notch { return live }
        for screen in NSScreen.screens {
            guard let id = screen.quartzID, CGDisplayIsBuiltin(id) == 1,
                  let notch = Panel.detectNotch(on: screen, size: screen.frame.size) else { continue }
            return notch
        }
        return nil
    }

    private func syncSpacer() {
        guard !exiting else { return }
        guard model.options.notchSpacer, let notch = builtInNotchGeometry() else {
            spacerHighlightWork?.cancel()
            spacerHighlightWork = nil
            spacerHighlighted = false
            if let spacerItem {
                NSStatusBar.system.removeStatusItem(spacerItem)
                self.spacerItem = nil
            }
            return
        }
        let width = notch.spacerWidth(padding: CGFloat(model.options.spacerPadding))
        if spacerItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: width)
            item.autosaveName = "NotchDesk.NotchSpacer"
            if let button = item.button {
                button.title = ""
                button.image = nil
                button.target = self
                button.action = #selector(toggleSpacerHighlight)
                button.toolTip = "NotchDesk 刘海隔断条：按住 ⌘ 拖动到刘海正中间"
                button.setAccessibilityLabel("NotchDesk 刘海隔断条")
            }
            spacerItem = item
        }
        spacerItem?.length = width
        renderSpacerAppearance(width: width)
    }

    private func renderSpacerAppearance(width: CGFloat) {
        guard let button = spacerItem?.button else { return }
        if !spacerHighlighted {
            button.title = ""
            button.image = nil
            return
        }
        let height: CGFloat = 20
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { rect in
            let inset = rect.insetBy(dx: 2, dy: 1)
            let path = NSBezierPath(roundedRect: inset, xRadius: 5, yRadius: 5)
            NSColor.controlAccentColor.withAlphaComponent(0.38).setFill()
            path.fill()
            NSColor.controlAccentColor.withAlphaComponent(0.95).setStroke()
            path.lineWidth = 1
            path.stroke()
            let text = width >= 150 ? "⌘ 拖到刘海正中" : "⌘ 拖动"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let size = (text as NSString).size(withAttributes: attrs)
            let origin = NSPoint(x: floor((rect.width - size.width) / 2),
                                 y: floor((rect.height - size.height) / 2))
            (text as NSString).draw(at: origin, withAttributes: attrs)
            return true
        }
        image.isTemplate = false
        button.title = ""
        button.image = image
    }

    @objc private func toggleSpacerHighlight() {
        guard model.options.notchSpacer else { return }
        if spacerItem == nil { syncSpacer() }
        guard let width = spacerItem?.length else { return }
        spacerHighlightWork?.cancel()
        spacerHighlightWork = nil
        spacerHighlighted.toggle()
        renderSpacerAppearance(width: width)
        if spacerHighlighted {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.spacerHighlighted = false
                if let w = self.spacerItem?.length { self.renderSpacerAppearance(width: w) }
            }
            spacerHighlightWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(8), execute: work)
        }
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
        case .pausedForDisplay:
            showPaused("检测到外接显示器或随航，已自动恢复内置屏。断开后可重新启动。")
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
        syncSpacer()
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
        spacerHighlightWork?.cancel()
        if let spacerItem { NSStatusBar.system.removeStatusItem(spacerItem) }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if !session.busy, setup?.isVisible == true { model.refresh(); resizeSetup() }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if session.busy { session.screenChanged() }
        else if setup?.isVisible == true { model.refresh(); resizeSetup() }
        syncSpacer()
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
