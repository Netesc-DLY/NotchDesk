import AppKit

/// 菜单栏自动隐藏时也能看见试用出口。不激活应用，不抢输入焦点，不注册快捷键。
@MainActor
final class TrialPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private let label = NSTextField(labelWithString: "")
    private let keepButton = FirstClickButton(title: "继续使用", target: nil, action: nil)
    private let restoreButton = FirstClickButton(title: "立即恢复", target: nil, action: nil)
    private let onKeep: () -> Void
    private let onRestore: () -> Void

    private final class FirstClickButton: NSButton {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    init(visibleFrame: CGRect, remaining: Int, keep: @escaping () -> Void, restore: @escaping () -> Void) {
        onKeep = keep
        onRestore = restore
        // AppKit 坐标从主屏左下角起算，避免覆盖 Dock、刘海、四个角及贴顶时的拖动路径。
        let rect = CGRect(x: floor(visibleFrame.midX - 196), y: visibleFrame.minY + 28,
                          width: 392, height: 54)
        super.init(contentRect: rect, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        hasShadow = true
        level = .floating
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]

        let material = NSVisualEffectView(frame: CGRect(origin: .zero, size: rect.size))
        material.wantsLayer = true
        material.layer?.cornerRadius = 14
        material.layer?.masksToBounds = true
        material.material = .popover
        material.state = .active
        contentView = material
        let icon = NSImageView(image: NSImage(systemSymbolName: "timer", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .controlAccentColor
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 17, weight: .medium)
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        for button in [restoreButton, keepButton] {
            button.bezelStyle = .rounded
            button.target = self
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        keepButton.action = #selector(TrialPanel.keep)
        keepButton.bezelColor = .controlAccentColor
        restoreButton.action = #selector(TrialPanel.restore)
        update(remaining)
        let stack = NSStackView(views: [icon, label, restoreButton, keepButton])
        stack.orientation = .horizontal
        stack.spacing = 10
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        material.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: material.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: material.trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: material.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20)
        ])
    }

    func update(_ remaining: Int) {
        label.stringValue = "试运行 · \(max(0, remaining)) 秒后自动恢复"
        keepButton.isEnabled = remaining > 0
    }

    @objc private func keep() { if keepButton.isEnabled { onKeep() } }
    @objc private func restore() { onRestore() }
}
