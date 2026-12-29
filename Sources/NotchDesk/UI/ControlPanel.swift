import AppKit
import SwiftUI
#if SWIFT_PACKAGE
import DeskCore
#endif

extension DesktopCorner {
    var title: String {
        switch self {
        case .topLeft: return "左上角"
        case .topRight: return "右上角"
        case .bottomLeft: return "左下角"
        case .bottomRight: return "右下角"
        }
    }
}

struct DesktopReadout: Equatable {
    let hz: Int
    let limit: Int
    let failedRateChange: Bool
    let elapsed: Int
    let remaining: Int?
    let input: Double
    let output: Double
    let median: Double
    let p95: Double
    let tool: String?
    let reserved: Int
    let physical: CGRect
    let desktop: CGRect
    var noteCheck: QuickNoteCheck.Result? = nil
    var colorSpace: ColorSpaceChoice = .displayP3
    var notch: NotchGeometry? = nil
    var coalesced: Int = 0
    var occlusion: MenuBarOcclusion = MenuBarOcclusion()

    var duration: String {
        String(format: "%02d:%02d:%02d", elapsed / 3600, elapsed / 60 % 60, elapsed % 60)
    }
    var rateNote: String {
        if failedRateChange { return "暂未调整采集速率，将自动重试" }
        if limit < hz { return "节能中，采集上限 \(limit) fps" }
        if input == 0 && output == 0 { return "桌面静止，等待画面变化" }
        if coalesced > 0 { return "采集上限 \(limit) fps · 合并 \(coalesced) 帧" }
        return "采集上限 \(limit) fps"
    }
    var colorSpaceTitle: String { colorSpace == .displayP3 ? "Display P3" : "sRGB" }
}

@MainActor
final class PanelModel: ObservableObject {
    private let defaults: UserDefaults?
    @Published var options: DesktopOptions {
        didSet {
            if let defaults, oldValue != options { options.save(defaults) }
            if oldValue != options { onOptionsChanged?() }
        }
    }
    var onOptionsChanged: (() -> Void)?
    @Published var allowedScreen = false
    @Published var allowedAX = false
    @Published var hardware = ""
    @Published var canStart = false
    @Published var supports120 = false
    @Published var supportsP3 = true
    @Published var notchSummary: String?
    @Published var progress: String?
    @Published var warning: String?
    @Published var hardwareWarning: String?
    @Published var note: String?
    @Published var paused: String?
    @Published var pausedTrial = false
    @Published var live: DesktopReadout?
    @Published var corners = CornerLayout(actions: [:])
    var start: (Bool) -> Void = { _ in }
    var cancel: () -> Void = {}
    var quit: () -> Void = {}
    var pause: () -> Void = {}
    var keep: () -> Void = {}
    var resume: () -> Void = {}
    var nudgeNotch: () -> Void = {}
    var highlightSpacer: () -> Void = {}

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        self.options = defaults.map { DesktopOptions.read($0) } ?? DesktopOptions()
    }

    var selectedRefresh: RefreshChoice {
        get { supports120 || !canStart ? options.refresh : .standard }
        set { if supports120 { options.refresh = newValue } }
    }
    var hz: Int { selectedRefresh.mode(maxFPS: supports120 ? 120 : 60) }
    var unlocked: Bool { allowedScreen && allowedAX && canStart && progress == nil && live == nil }
    var quickNote: DesktopCorner? {
        corners.quickNoteCorners.first
    }

    var refreshNote: String {
        if !canStart { return "连接单台内置显示器并使用 2× HiDPI 后可选择刷新率。" }
        if !supports120 { return "当前显示器最高可选 60 Hz。原有偏好已保留。" }
        switch options.refresh {
        case .automatic: return "优先 120 Hz，低电量模式或温度过高时降低采集帧率。"
        case .standard: return "使用 60 Hz 虚拟桌面，降低持续显示时的功耗。"
        case .high: return "使用 120 Hz 虚拟桌面，实际帧率随画面变化。"
        }
    }

    func refresh() {
        guard progress == nil, live == nil else { return }
        let access = Access()
        allowedScreen = access.recording
        allowedAX = access.accessibility
        corners = DockCorners.read()
        do {
            let panel = try Panel.inspect()
            let size = panel.format
            hardware = "\(Int(size.points.width)) × \(Int(size.points.height)) 点   ·   \(Int(size.pixels.width)) × \(Int(size.pixels.height)) 像素"
            canStart = true
            hardwareWarning = nil
            supports120 = panel.maxFPS >= 120
            supportsP3 = panel.supportsDisplayP3
            if let notch = panel.notch {
                notchSummary = "左 \(Int(notch.leftWing.width)) / 右 \(Int(notch.rightWing.width)) pt 可用 · 刘海宽 \(Int(notch.width)) pt"
            } else {
                notchSummary = nil
            }
        } catch {
            hardware = "需要单台内置 Retina 显示器"
            canStart = false
            supports120 = false
            supportsP3 = false
            notchSummary = nil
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
    private var working: Bool { model.progress != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            header
            if let live = model.live {
                Dashboard(data: live, model: model)
            } else {
                settings.disabled(working)
                feedback
                Divider()
                actions
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 20)
        .frame(width: 566)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 58, height: 58)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("NotchDesk").font(.system(size: 23, weight: .semibold))
                    Text("2.2.3").font(.caption).foregroundStyle(.secondary)
                }
                Text(model.live == nil ? "将普通窗口拖到刘海两侧" : "内置显示器   ·   \(model.hardware)")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let live = model.live {
                status(live.remaining == nil ? "运行中" : "试运行", .green)
            } else {
                if working { status("启动中", .orange) }
                else if model.warning != nil || model.hardwareWarning != nil { status("需要检查", .orange) }
                else if model.paused != nil { status("已暂停", .orange) }
                else if model.unlocked { status("可启动", .green) }
                Button {
                    model.warning = nil
                    model.note = nil
                    model.refresh()
                } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("重新检查权限和显示模式")
                    .accessibilityLabel("重新检查").disabled(working)
            }
        }
    }

    private func status(_ title: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.callout.weight(.medium))
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text("内置显示器").fontWeight(.medium)
                    Spacer()
                    Text(model.hardware).font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Label("刷新率", systemImage: "speedometer")
                    Spacer()
                    Picker("刷新率", selection: $model.selectedRefresh) {
                        Text("自动").tag(RefreshChoice.automatic)
                        Text("120 Hz").tag(RefreshChoice.high)
                        Text("60 Hz").tag(RefreshChoice.standard)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 222)
                    .disabled(!model.supports120)
                }
                Text(model.refreshNote).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Label("色彩空间", systemImage: "paintpalette")
                    Spacer()
                    Picker("色彩空间", selection: $model.options.colorSpace) {
                        Text("Display P3").tag(ColorSpaceChoice.displayP3)
                        Text("sRGB").tag(ColorSpaceChoice.sRGB)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 176)
                    .disabled(!model.supportsP3)
                }
                Divider()
                settingSwitch("低延迟显示", detail: "如果出现撕裂，关闭后使用垂直同步。", value: $model.options.lowLatency)
                settingSwitch("自动移入普通窗口", detail: "将留在内置屏上的普通窗口移到虚拟主屏。", value: $model.options.gatherWindows)
                settingSwitch("刘海光标提示", detail: "光标进入物理摄像头遮挡区时显示细条指引。", value: $model.options.notchGuide)
                Divider()
                settingSwitch("刘海透明隔断条", detail: "按住 ⌘ 拖至刘海正中，把右侧图标分流到刘海两侧。", value: $model.options.notchSpacer)
                if model.options.notchSpacer {
                    HStack(spacing: 8) {
                        Text("安全边距").font(.callout).foregroundStyle(.secondary)
                        Picker("安全边距", selection: $model.options.spacerPadding) {
                            ForEach(DesktopOptions.allowedSpacerPaddings, id: \.self) { pad in
                                Text("\(pad) pt").tag(pad)
                            }
                        }
                        .labelsHidden().pickerStyle(.segmented).frame(width: 210)
                        Spacer()
                        Button("高亮 8 秒", action: model.highlightSpacer)
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }.deskCard()

            VStack(alignment: .leading, spacing: 9) {
                Text("系统权限").font(.headline)
                permission("录屏与系统录音", detail: "仅镜像虚拟桌面，不录音、不存图。", symbol: "display",
                           allowed: model.allowedScreen) {
                    Access.requestScreen()
                    model.refresh()
                }
                Divider()
                permission("辅助功能", detail: "限制指针范围并管理普通窗口。", symbol: "accessibility",
                           allowed: model.allowedAX) {
                    Access.requestAX()
                    model.refresh()
                }
            }.deskCard()

            VStack(alignment: .leading, spacing: 8) {
                preference("自动隐藏和显示菜单栏请选择“始终”。", "控制中心", "ControlCenter")
                preference(model.quickNote.map { "为快速备忘录保留\($0.title)。" }
                           ?? "启动时自动避开已设置的触发角。", "触发角设置", "Desktop")
                Label("微信、有道及主流截图工具兼容已开启", systemImage: "rectangle.dashed")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 3)
        }
    }

    private func preference(_ text: String, _ label: String, _ name: String) -> some View {
        HStack {
            Text(text).font(.callout)
            Spacer(minLength: 10)
            Button(label) { model.preferences(name) }.buttonStyle(.link)
        }
    }

    private func settingSwitch(_ name: String, detail: String, value: Binding<Bool>) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).fontWeight(.medium)
                Text(detail).foregroundStyle(.secondary).font(.callout)
            }
            Spacer()
            Toggle(name, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel(name)
        }
    }

    private func permission(_ title: String, detail: String, symbol: String, allowed: Bool,
                            action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(Color.accentColor).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if allowed { Label("已允许", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.callout) }
            else { Button("授权…", action: action).frame(minWidth: 68).accessibilityLabel("授权\(title)") }
        }
    }

    @ViewBuilder private var feedback: some View {
        Group {
            if let progress = model.progress {
                HStack { ProgressView().controlSize(.small); Text(progress) }
            } else if let warning = model.warning ?? model.hardwareWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else if !model.allowedAX || !model.allowedScreen {
                Text("授权后退出并重开。更新后若权限失效，请移除旧条目并重新添加此应用。")
                    .foregroundStyle(.secondary)
            } else if let paused = model.paused {
                Label(paused, systemImage: "pause.circle").foregroundStyle(.secondary)
            } else if let note = model.note {
                Label(note, systemImage: "checkmark.circle").foregroundStyle(.secondary)
            } else {
                Text("切换主屏会重排窗口。试运行时可点“继续使用”，否则 15 秒后自动恢复。").foregroundStyle(.secondary)
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        HStack {
            Button("退出", action: model.quit).keyboardShortcut("q", modifiers: .command)
            Spacer()
            Text("紧急退出  ⌃⌥⌘Q").font(.callout).foregroundStyle(.secondary)
            Spacer()
            if working {
                Button("取消并恢复", action: model.cancel).keyboardShortcut(.cancelAction)
            } else {
                let resumeTrial = model.paused != nil && model.pausedTrial
                let resumeNormal = model.paused != nil && !model.pausedTrial
                Button(resumeTrial ? "重新试运行 15 秒" : "试运行 15 秒") {
                    if resumeTrial { model.resume() }
                    else { model.start(true) }
                }.disabled(!model.unlocked)
                Button(resumeNormal ? "恢复全局桌面" : "启动全局桌面") {
                    if resumeNormal { model.resume() }
                    else { model.start(false) }
                }
                .buttonStyle(.borderedProminent).disabled(!model.unlocked)
            }
        }.controlSize(.large)
    }
}

private struct Dashboard: View {
    let data: DesktopReadout
    @ObservedObject var model: PanelModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let left = data.remaining {
                HStack {
                    Image(systemName: "timer").foregroundStyle(Color.accentColor)
                    Text("\(left) 秒后自动恢复内置屏").monospacedDigit()
                    Spacer()
                    Button("继续使用", action: model.keep)
                        .buttonStyle(.borderedProminent).disabled(left == 0)
                }.deskCard()
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("最近两秒").font(.headline)
                    Spacer()
                    Text(data.rateNote).foregroundStyle(.secondary).font(.callout)
                }
                HStack(spacing: 12) {
                    metric("采集", data.input, "fps")
                    metric("呈现", data.output, "fps")
                    metric("送显中位数", data.median, "ms")
                    metric("送显 P95", data.p95, "ms")
                }
                Divider()
                Text("送显耗时从收到画面起算。静止时会降低帧率，隐藏此窗口可停止统计刷新。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.deskCard()
            VStack(spacing: 12) {
                row("显示模式", "\(data.hz) Hz  ·  \(data.colorSpaceTitle)  ·  \(model.options.lowLatency ? "低延迟" : "垂直同步")")
                row("运行时长", data.duration)
                row("顶部预留", notchDetail(data))
                if data.notch != nil {
                    row("菜单栏盲区", occlusionSummary(data.occlusion))
                }
                row("系统触发角", cornerInfo)
                row("截图与翻译", data.tool.map { "\($0) 正在框选" } ?? "微信、有道及主流工具兼容已开启")
            }.deskCard()
            HStack {
                Text("紧急退出  ⌃⌥⌘Q").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("暂停镜像", action: model.pause)
                Button("停止并恢复内置屏", action: model.cancel)
            }.controlSize(.large)
        }
    }

    private func occlusionSummary(_ state: MenuBarOcclusion) -> String {
        if state.occludedCount > 0 {
            return "有 \(state.occludedCount) 个图标被刘海遮挡 · 请 ⌘ 拖入隔断条"
        }
        if state.spacerAligned {
            return "隔断条已就位 · 无图标遮挡"
        }
        return "无图标遮挡"
    }

    private func notchDetail(_ data: DesktopReadout) -> String {
        guard let notch = data.notch else { return "\(data.reserved) 点" }
        return "\(data.reserved) 点  ·  左 \(Int(notch.leftWing.width)) / 右 \(Int(notch.rightWing.width)) pt"
    }

    private var cornerInfo: String {
        switch data.noteCheck {
        case .seen(let corner): return "\(corner.title) · 已检测到快速备忘录浮窗"
        case .unknown(let corner): return "\(corner.title) · 未确认浮窗，可用 fn + Q"
        case nil: break
        }
        let blocked = model.corners.blockedCorners(desktop: data.desktop, panel: data.physical)
        let affected = DesktopCorner.allCases.filter { blocked.contains($0) && (model.corners.actions[$0] ?? 0) > 1 }
        if !affected.isEmpty {
            return affected.map(\.title).joined(separator: "、") + "与副屏相接"
        }
        if let corner = model.quickNote { return "\(corner.title) · 停留以检测快速备忘录" }
        return "已避开已配置的触发角"
    }

    private func metric(_ label: String, _ value: Double, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value > 0 ? String(format: "%.1f", value) : "—")
                    .font(.system(size: 22, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(unit).font(.callout).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit()
        }
    }
}

private extension View {
    func deskCard() -> some View {
        padding(14)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.8),
                        in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(.separator, lineWidth: 0.5))
    }
}
