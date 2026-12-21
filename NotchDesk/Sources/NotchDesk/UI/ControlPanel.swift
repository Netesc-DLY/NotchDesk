import AppKit
import SwiftUI

@MainActor
final class PanelModel: ObservableObject {
    @Published var allowedScreen = false
    @Published var allowedAX = false
    @Published var hardware = ""
    @Published var canStart = false
    @Published var supports120 = false
    @Published var hz = 120
    @Published var lowLatency = true
    @Published var progress: String?
    @Published var warning: String?
    @Published var hardwareWarning: String?
    @Published var note: String?
    var start: (Bool) -> Void = { _ in }
    var cancel: () -> Void = {}
    var quit: () -> Void = {}

    var unlocked: Bool { allowedScreen && allowedAX && canStart && progress == nil }

    func refresh() {
        guard progress == nil else { return }
        let access = Access()
        allowedScreen = access.recording
        allowedAX = access.accessibility
        do {
            let panel = try Panel.inspect()
            let size = panel.format
            hardware = "\(Int(size.points.width)) × \(Int(size.points.height)) 点  ·  \(Int(size.pixels.width)) × \(Int(size.pixels.height)) 像素"
            canStart = true
            hardwareWarning = nil
            supports120 = panel.maxFPS >= 120
            if !supports120 { hz = 60 }
        } catch {
            hardware = "需要单台内置 Retina 显示器"
            canStart = false
            hardwareWarning = error.localizedDescription
        }
    }

    func preferences(_ name: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.\(name)-Settings.extension")
            else { return }
        NSWorkspace.shared.open(url)
    }
}

struct ControlPanel: View {
    @ObservedObject var model: PanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 68, height: 68)
                VStack(alignment: .leading, spacing: 5) {
                    Text("NotchDesk").font(.system(size: 24, weight: .semibold))
                    Text("将普通窗口拖到刘海两侧").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("重新检查权限和显示模式")
                    .accessibilityLabel("重新检查").disabled(model.progress != nil)
            }
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("内置显示器").fontWeight(.medium)
                    Text(model.hardware).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("目标刷新率", selection: $model.hz) {
                    Text("60 Hz").tag(60)
                    Text("120 Hz").tag(120)
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 150)
                .disabled(!model.supports120 || model.progress != nil)
            }
            .padding(14).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Toggle("低延迟显示", isOn: $model.lowLatency).toggleStyle(.switch).controlSize(.small)
                        .disabled(model.progress != nil)
                    Spacer()
                    Text(model.lowLatency ? "若出现撕裂，可关闭以启用垂直同步" : "已启用垂直同步")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Label("已开启微信截图与有道翻译保护。也可从菜单栏暂时切回单屏。", systemImage: "rectangle.dashed")
                    .font(.caption).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("系统权限").font(.headline)
                VStack(spacing: 0) {
                    permission("录屏与系统录音", detail: "只显示虚拟桌面，不采集音频或保存画面。",
                               symbol: "display", allowed: model.allowedScreen) {
                        Access.requestScreen()
                        model.refresh()
                    }
                    Divider().padding(.leading, 48)
                    permission("辅助功能", detail: "自动移入普通窗口，并限制指针范围。",
                               symbol: "accessibility", allowed: model.allowedAX) {
                        Access.requestAX()
                        model.refresh()
                    }
                }.background(.background, in: RoundedRectangle(cornerRadius: 10))
                  .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator, lineWidth: 0.5))
            }
            .disabled(model.progress != nil)
            VStack(alignment: .leading, spacing: 8) {
                Text("顶部拖移设置").font(.headline)
                setting("将“自动隐藏和显示菜单栏”设为“始终”。", button: "控制中心", name: "ControlCenter")
                setting("若拖到顶部会放大，请关闭拖到菜单栏填满屏幕。", button: "桌面与程序坞", name: "Desktop")
            }.disabled(model.progress != nil)

            HStack(spacing: 7) {
                Image(systemName: "escape")
                Text("紧急退出并恢复内置屏")
                Spacer()
                ForEach(["⌃", "⌥", "⌘", "Q"], id: \.self) { key in
                    Text(key).font(.system(size: 14, weight: .medium)).frame(width: 26, height: 24)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                }
            }.foregroundStyle(.primary)
            Divider()
            feedback
            HStack {
                Button("退出", action: model.quit).keyboardShortcut("q", modifiers: .command)
                Spacer()
                if model.progress != nil {
                    Button("取消并恢复", action: model.cancel).keyboardShortcut(.cancelAction)
                } else {
                    Button("试运行 15 秒") { model.start(true) }
                        .disabled(!model.unlocked)
                    Button("启动全局桌面") { model.start(false) }
                        .buttonStyle(.borderedProminent).disabled(!model.unlocked)
                }
            }.controlSize(.large)
        }
        .padding(.horizontal, 24).padding(.bottom, 22).padding(.top, 10)
        .frame(width: 520)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private var feedback: some View {
        if let message = model.progress {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(message).font(.callout)
            }
        } else if let problem = model.warning ?? model.hardwareWarning {
            Label(problem, systemImage: "exclamationmark.triangle.fill").font(.callout)
                .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        } else if let note = model.note {
            Label(note, systemImage: "checkmark.circle").font(.callout).foregroundStyle(.secondary)
        } else {
            Text(model.unlocked ? "切换主屏会重排窗口。首次使用建议先试运行。" : "授权后请退出并重开 NotchDesk，再试运行。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func permission(_ title: String, detail: String, symbol: String, allowed: Bool,
                            action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 19)).foregroundStyle(Color.accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if allowed {
                Label("已允许", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout)
            } else { Button("授权…", action: action).frame(minWidth: 66) }
        }.padding(.horizontal, 12).padding(.vertical, 11)
    }

    private func setting(_ text: String, button: String, name: String) -> some View {
        HStack {
            Text(text).font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button(button) { model.preferences(name) }.buttonStyle(.link)
        }
    }
}
