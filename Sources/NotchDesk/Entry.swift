import AppKit
#if SWIFT_PACKAGE
import DisplayBridge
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
                print("HiDPI \(Int(f.points.width))×\(Int(f.points.height)) pt / \(Int(f.pixels.width))×\(Int(f.pixels.height)) px · max \(panel.maxFPS) Hz")
                print("CGVirtualDisplay API ✓  Metal pipeline ✓")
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
