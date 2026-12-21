import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let lifetime = Lifetime()
    private let session = DesktopSession()
    private let model = PanelModel()
    private var tray: NSStatusItem?
    private var setup: NSWindow?
    private var prior: NSRunningApplication?
    private var live = false
    private var pausedForCapture = false
    private var trialSession = false
    private var exiting = false
    private var statusLine = "尚未启动"
    private var observers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        prior = NSWorkspace.shared.frontmostApplication
        lifetime.observe(quit: { [weak self] in self?.quit() }, suspend: { [weak self] in
            guard let self, self.session.busy else { return }
            self.session.stop("休眠或切换用户前已停止镜像。", report: false)
            self.live = false
            self.model.progress = nil
            self.statusLine = "镜像已暂停"
            self.rebuildMenu()
        })
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        tray = item
        model.start = { [weak self] trial in
            self?.launchDesktop(trial: trial)
        }
        model.cancel = { [weak self] in self?.stop() }
        model.quit = { [weak self] in self?.quit() }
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

    private func update(_ status: DesktopSession.Status) {
        guard !exiting else { return }
        switch status {
        case .preparing(let step):
            model.warning = nil
            model.note = nil
            model.progress = step
            statusLine = step
        case let .live(hz, topInset, trial):
            live = true
            statusLine = "\(trial ? "试运行" : "全局桌面") · \(hz) Hz · 顶部预留 \(topInset) pt"
            setup?.orderOut(nil)
            if NSApp.isActive, let prior, !prior.isTerminated, prior.processIdentifier != getpid() {
                NSApp.yieldActivation(to: prior)
                _ = prior.activate(options: [])
            }
        case .pausedForTool:
            live = false
            pausedForCapture = true
            model.progress = nil
            statusLine = "已暂停 · 内置屏原生桌面"
        case let .finished(message, problem):
            live = false
            model.progress = nil
            model.warning = problem ? message : nil
            model.note = problem ? nil : message
            statusLine = "未运行"
            showSetup()
        }
        resizeSetup()
        rebuildMenu()
    }

    private func rebuildMenu() {
        guard let tray else { return }
        let icon = NSImage(systemSymbolName: live ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle",
                           accessibilityDescription: "NotchDesk")
        icon?.isTemplate = true
        tray.button?.image = icon
        tray.button?.toolTip = "NotchDesk · \(statusLine)"
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: statusLine, action: nil, keyEquivalent: "").isEnabled = false
        if live { menu.addItem(withTitle: "正在统计帧率", action: nil, keyEquivalent: "").isEnabled = false }
        menu.addItem(.separator())
        if session.busy {
            if live {
                menu.addItem(withTitle: "暂停镜像，使用原生截图或翻译", action: #selector(pauseForCapture),
                             keyEquivalent: "").target = self
            }
            menu.addItem(withTitle: "停止并恢复内置屏", action: #selector(stop), keyEquivalent: "").target = self
        } else {
            if pausedForCapture {
                menu.addItem(withTitle: "恢复全局桌面 · \(model.hz) Hz", action: #selector(resumeAfterCapture),
                             keyEquivalent: "").target = self
            }
            menu.addItem(withTitle: "打开 NotchDesk…", action: #selector(showSetup), keyEquivalent: "").target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: session.busy ? "退出并恢复    ⌃⌥⌘Q" : "退出 NotchDesk",
                     action: #selector(quit), keyEquivalent: "").target = self
        tray.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        // 仅在菜单打开时读取统计，避免菜单栏自身产生连续的桌面刷新。
        if live, let stats = session.displayStats, menu.items.count > 1 {
            menu.items[1].title = stats
        }
    }

    @objc private func showSetup() {
        guard !session.busy, !exiting else { return }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() {
            prior = front
        }
        model.refresh()
        if setup == nil {
            let view = NSHostingView(rootView: ControlPanel(model: model))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                                  styleMask: [.titled, .closable, .miniaturizable],
                                  backing: .buffered, defer: false)
            window.title = "NotchDesk"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isReleasedWhenClosed = false
            window.isMovableByWindowBackground = true
            window.contentView = view
            window.delegate = self
            window.center()
            setup = window
        }
        resizeSetup()
        if setup?.screen == nil || setup?.screen?.quartzID != CGMainDisplayID() { setup?.center() }
        NSApp.activate()
        setup?.makeKeyAndOrderFront(nil)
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
        pausedForCapture = false
        trialSession = trial
        session.start(hz: model.hz, trial: trial, lowLatency: model.lowLatency)
    }

    // 单屏兼容回退。完整释放 SCStream、输入边界和虚拟屏，不弹设置窗口抢走截图焦点。
    @objc private func pauseForCapture() {
        guard live else { return }
        session.pauseForTool()
    }

    @objc private func resumeAfterCapture() {
        guard pausedForCapture, !session.busy else { return }
        model.refresh()
        guard model.unlocked else { showSetup(); return }
        launchDesktop(trial: trialSession)
    }

    @objc private func quit() {
        guard !exiting else { return }
        exiting = true
        session.stop(report: false, quitting: true)
        NSApp.terminate(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        exiting = true
        session.stop(report: false, quitting: true)
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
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
        if !session.busy { showSetup() }
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if session.busy, !live { stop(); return false }
        return true
    }
}
