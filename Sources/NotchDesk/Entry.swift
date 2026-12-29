import AppKit
#if SWIFT_PACKAGE
import DisplayBridge
import DeskCore
#endif

@main
enum Entry {
    @MainActor static func main() {
        let flag = CommandLine.arguments.dropFirst().first
        if flag == "--guardian" || flag == "--guardian-self-check" {
            GuardianProcess().run(selfCheck: flag == "--guardian-self-check")
        }

        let app = NSApplication.shared
        // XCTest 宿主不申请权限、不显示设置、不创建虚拟屏。
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
            NSClassFromString("XCTestCase") != nil {
            app.setActivationPolicy(.prohibited)
            app.run()
            return
        }
        if flag == "--check" {
            app.setActivationPolicy(.prohibited)
            do {
                let panel = try Panel.inspect()
                _ = try MetalPipe()
                guard NDVirtualScreen.isAvailable else { throw DeskError("虚拟屏私有接口缺失。") }
                let f = panel.format
                let preferences = DockCorners.read()
                let options = DesktopOptions.read(.standard)
                let mode = options.refresh.mode(maxFPS: panel.maxFPS)
                let limit = options.refresh.capture(mode: mode, powerSaving: DesktopSession.powerSaving)
                print("HiDPI \(Int(f.points.width))×\(Int(f.points.height)) pt / \(Int(f.pixels.width))×\(Int(f.pixels.height)) px · max \(panel.maxFPS) Hz")
                print("色彩空间支持 Display P3: \(panel.supportsDisplayP3 ? "是" : "否") · 当前计划 \(options.colorSpace == .displayP3 && panel.supportsDisplayP3 ? "Display P3" : "sRGB")")
                if let notch = panel.notch {
                    print("物理刘海 \(Int(notch.width))×\(Int(notch.height)) pt · 左翼 \(Int(notch.leftWing.width)) pt / 右翼 \(Int(notch.rightWing.width)) pt")
                }
                print("CGVirtualDisplay API ✓  Metal pipeline ✓")
                print("虚拟桌面计划 \(mode) Hz · 采集上限 \(limit) fps")
                let notes = preferences.quickNoteCorners
                if !notes.isEmpty { print("快速备忘录 · " + notes.map(\.title).joined(separator: "、")) }
                if let offset = preferences.candidates(size: f.points).first {
                    print("预计接点 · \(preferences.preferred.title) (\(Int(offset.x)), \(Int(offset.y)))")
                }
                print("只读检查完成。未创建屏幕、申请权限或抓取画面。")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
        if flag == "--check-guardian" {
            app.setActivationPolicy(.prohibited)
            checkGuardian()
            app.run()
            return
        }
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    @MainActor private static func checkGuardian() {
        // 仅测试注册、心跳和 SIGTERM 的有序退出，不安装鼠标 tap 或变更屏幕。
        Task { @MainActor in
            let link = GuardianLink()
            let lifetime = Lifetime()
            lifetime.observe(quit: {
                guard link.ready else { link.stop(); exit(1) }
                link.stop()
                print("⌃⌥⌘Q registration, heartbeat, local Carbon event → SIGTERM ✓")
                exit(0)
            }, suspend: { link.stop(); exit(1) })
            do {
                try link.start(selfCheck: true) { message in
                    FileHandle.standardError.write(Data("\(message)\n".utf8))
                    link.stop()
                    exit(1)
                }
                try await link.waitForRegistration()
                try await Task.sleep(for: .seconds(4))
                link.stop()
                lifetime.cancel()
                FileHandle.standardError.write(Data("未收到守护进程的 SIGTERM。\n".utf8))
                exit(1)
            } catch {
                link.stop()
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
        }
    }
}
