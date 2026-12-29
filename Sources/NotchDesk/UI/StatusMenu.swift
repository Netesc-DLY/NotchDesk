import AppKit

/// 菜单和窗口共用一组动作。所有菜单项的 keyEquivalent 都为空，紧急键由独立守护进程注册。
@MainActor
final class StatusMenu: NSMenu {
    private let model: PanelModel
    private let openPanel: () -> Void
    private var stats: NSMenuItem?
    private var keepItem: NSMenuItem?

    init(model: PanelModel, status: String, openPanel: @escaping () -> Void) {
        self.model = model
        self.openPanel = openPanel
        super.init(title: "NotchDesk")
        autoenablesItems = false
        let working = model.live != nil || model.progress != nil
        addItem(withTitle: status, action: nil, keyEquivalent: "").isEnabled = false
        if let current = model.live {
            stats = addItem(withTitle: current.menuStats, action: nil, keyEquivalent: "")
            stats?.isEnabled = false
        }
        addItem(.separator())
        if let current = model.live {
            if current.remaining != nil {
                keepItem = command("继续使用，不再倒计时", #selector(keep))
            }
            if current.notch != nil {
                command("将当前窗口移出刘海区", #selector(nudgeNotch))
            }
            if model.options.notchSpacer {
                command("高亮刘海隔断条（方便 ⌘ 拖动）", #selector(highlightSpacer))
            }
            command("打开运行面板…", #selector(showPanel))
            command("暂停镜像，使用原生截图或翻译", #selector(pause))
            command("停止并恢复内置屏", #selector(stop))
            refresh(current)
        } else if working {
            command("取消并恢复", #selector(stop))
        } else {
            if model.paused != nil {
                command(model.pausedTrial ? "重新试运行 15 秒" : "恢复全局桌面", #selector(resume))
            }
            if model.options.notchSpacer {
                command("高亮刘海隔断条（方便 ⌘ 拖动）", #selector(highlightSpacer))
            }
            command("打开 NotchDesk…", #selector(showPanel))
        }
        addItem(.separator())
        command(working ? "退出并恢复    ⌃⌥⌘Q" : "退出 NotchDesk", #selector(quit))
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        model = PanelModel()
        openPanel = {}
        super.init(coder: coder)
    }

    func refresh(_ current: DesktopReadout) {
        stats?.title = current.menuStats
        keepItem?.isEnabled = (current.remaining ?? 0) > 0
    }

    @discardableResult private func command(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = true
        return item
    }

    @objc private func keep() { model.keep() }
    @objc private func nudgeNotch() { model.nudgeNotch() }
    @objc private func highlightSpacer() { model.highlightSpacer() }
    @objc private func pause() { model.pause() }
    @objc private func stop() { model.cancel() }
    @objc private func resume() { model.resume() }
    @objc private func showPanel() { openPanel() }
    @objc private func quit() { model.quit() }
}

extension DesktopReadout {
    var menuStats: String {
        if input == 0 && output == 0 { return "近 2 秒无新画面" }
        let latency = median > 0 ? String(format: "%.1f ms", median) : "—"
        return String(format: "近 2 秒   采集 %.0f  ·  呈现 %.0f fps  ·  中位耗时 ", input, output) + latency
    }
}
