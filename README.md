# NotchDesk 2.2.3

在带刘海的 Apple Silicon MacBook 上，将整个桌面放入无刘海的 **2× HiDPI 虚拟主屏**，再通过零拷贝 Metal 管线按 **1∶1** 呈现在内置屏上。普通窗口可自由拖到刘海两侧的屏幕区域，无需逐个选择窗口，也无需关闭 SIP。

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple)
![Apple Silicon](https://img.shields.io/badge/arch-arm64-blue)
![Swift 5 / Xcode 16.4](https://img.shields.io/badge/Xcode-16.4%2B-147EFB?logo=xcode)
![License: MIT](https://img.shields.io/badge/License-MIT-green)

> **按 Control + Option + Command + Q（⌃⌥⌘Q）可随时紧急退出并恢复内置屏。** 首次使用请先保存工作，点击**试运行 15 秒**。启动应用只打开设置窗口，点击试运行或启动按钮后才会切换主屏。

<img src="Docs/Setup.png" width="520" alt="NotchDesk 设置窗口预览">

---

## 核心功能一览

- **无刘海 2× HiDPI 虚拟主屏**：将内置屏全部像素作为普通桌面使用（14 寸默认 `1512 × 982 pt` / `3024 × 1964 px`），支持 `120 Hz / 60 Hz / 自动`（低电量模式或热压力升高时自动降为 60 fps 采集，无需重建虚拟屏）。
- **Display P3 广色域端到端管线**：`ScreenCaptureKit` 与 `CAMetalLayer` / `MTKView` 支持 **`Display P3` / `sRGB`** 切换，广色域内置屏默认开启 `Display P3`，兼容旧版偏好设置。
- **物理刘海几何与防遮挡工具**：
  - **刘海透明隔断条（`Notch Spacer`）**：内置可开关的透明 `NSStatusItem`（支持 `0 / 12 / 20 / 32 pt` 安全边距，通过 `autosaveName` 记住位置）。点“高亮 8 秒”后按住 `⌘` 拖到刘海正中一次，即可将右侧溢出的图标分流到刘海左侧空地。
  - **菜单栏盲区实时检测**：每 2 秒仅读取层 `25` 的窗口 `bounds` 元数据（零像素、零标题），实时提示是否仍有第三方图标落入物理刘海区域以及隔断条是否就位。
  - **刘海光标提示**：可选的极细 `CAShapeLayer` 指示条，仅在光标进入摄像头遮挡区时淡入，零额外着色器开销。
  - **一键移出刘海区**：菜单栏提供“将当前窗口移出刘海区”，自动将标题栏被遮挡的前台标准窗口下移到刘海下方。
- **Quick Look（空格预览）与浮窗救回**：针对按空格预览、访达浮窗及打开/存储面板（`layer 0...24`），一旦落在被覆盖的物理屏上，会在 400 ms 心跳检测中自动迁回可见虚拟主屏。
- **外接屏 / 随航自动暂停**：运行中接入外接显示器或随航时静默恢复内置屏，不再弹出报错警告。
- **主流截图与翻译工具兼容**：识别 **微信、网易有道翻译、Shottr、Snipaste、CleanShot X、iShot、Bob、QQ** 的双屏全屏选区遮罩，避免选区被物理屏副本盖住。
- **系统触发角避让**：只读 Dock 触发角偏好及修饰键（含未显式写入时的默认右下角快速备忘录 `14`），优先将另一块屏接在空闲角。
- **安全退出与独立守护进程**：独立 `Guardian` 子进程注册 `⌃⌥⌘Q` 并双向交换心跳，主线程卡死、睡眠、合盖、注销或收到中断信号时都会优先恢复内置屏。

> 完整版本演进见 [CHANGELOG.md](CHANGELOG.md)。

---

## 快速开始

1. **环境准备**：保持内置屏打开，断开外接屏、随航和其他虚拟屏，关闭系统显示器镜像。建议使用 14 英寸机型默认的 **1512 × 982 点 / 3024 × 1964 像素**（也支持其他 2× HiDPI 缩放模式）。
2. **授权**：打开 `NotchDesk.app`，在“系统设置 → 隐私与安全性”中允许同一份应用使用：
   - **录屏与系统录音**（仅镜像虚拟桌面画面，不录音、不存图）
   - **辅助功能**（限制鼠标边界、迁移窗口与空格预览面板）
   
   授权后退出并重开应用。
3. **系统菜单栏设置**（应用不会替你修改全局设置）：
   - 在“系统设置 → 控制中心 → 自动隐藏和显示菜单栏”中选择**始终**；
   - 若不希望窗口贴顶自动最大化，可在“桌面与程序坞 → 窗口”关闭拖到菜单栏填满屏幕的选项。
4. **摆放刘海透明隔断条（推荐）**：
   - 点设置页的**高亮 8 秒**（或菜单栏“高亮刘海隔断条”），顶部会出现蓝色半透明条 `⌘ 拖到刘海正中`；
   - **按住 `⌘` 把它拖到物理刘海正中间**（让原本会被刘海挡住的右侧图标分流到刘海左边空地）；
   - 8 秒后隔断条自动恢复全透明，重启后仍记住位置。
5. **试运行 15 秒**：
   - 点击**试运行 15 秒**（从 Metal 首帧实际呈现后起算）；
   - 尝试拖动窗口到刘海两侧、选中文件按空格预览、鼠标滑过刘海区观察指示条；
   - 点击屏幕下方**继续使用**保留桌面，或点击**立即恢复**提前退出；无操作时到期自动恢复。
6. **停止与紧急退出**：
   - 唤出顶部菜单栏 → 点击双矩形图标 → **停止并恢复内置屏**；
   - 随时按 **⌃⌥⌘Q** 可紧急退出并恢复内置屏。

---

## 常见问题（FAQ）

### 1. 为什么真机上菜单栏中间的图标会被刘海挡住？
因为虚拟主屏向 macOS 报告无刘海（`safeAreaInsets.top == 0`），当右侧状态栏图标较多时，macOS 会连续排布穿过物理刘海盲区（14 寸实测 `x = 663..848 pt`，宽 `185 pt`）。数字截图里一切完整，但肉眼视角会被实体黑刘海遮挡。
- **解决**：使用内置的 **刘海透明隔断条** 按住 `⌘` 拖到刘海正中一次，把溢出的图标推到刘海左边空地；若连左翼都放不下，建议搭配开源的 [Ice](https://github.com/jordanbaird/Ice)（支持第二行 *Ice Bar* 浮动托盘）。
- **限制**：macOS 原生菜单栏为单行横向布局，第三方合规软件无法将其改成两行，也无法强行移动其他应用的图标。

### 2. 为什么按空格“快速查看（Quick Look）”有时看不到预览窗口？
macOS 的 `QLPreviewPanel`（`com.apple.finder` / `QuickLookUIService`）属于浮窗（通常 `layer == 3`、`AXFloatingWindow`），切换主屏后可能沿用被覆盖物理屏的坐标。
- **2.2.1 优化**：`WindowGatherer` 现已在 `400 ms` 健康检查中快速扫描并迁回这类浮窗与打开/存储面板（不涉及任何私有内容读取）。
- **已知例外**：受 DRM 保护的视频、部分独占全屏预览或第三方插件渲染异常可能仍无法被 `ScreenCaptureKit` 捕获；此时可在菜单栏点击**暂停镜像**临时回到原生单屏查看。

### 3. 刘海左边那个蓝/紫色小图标是什么？可以去掉吗？
那是 macOS 15 对 `ScreenCaptureKit` 录屏流的**系统级强制指示标志**，合规软件无法也不应该隐藏或绕过它。

### 4. 重新编译后权限开关已打开却仍提示无权限？
macOS TCC 按签名身份记录权限。本地临时（ad-hoc）签名重新编译后会变更身份。你可以：
- 先退出 NotchDesk，在隐私列表中**移除旧条目并重新添加**；或
- 在“钥匙串访问”创建一个自签名“代码签名”证书，然后运行：
  ```bash
  ./Scripts/sign-local.sh "NotchDesk Local"
  ```

### 5. 微信截图、网易有道翻译等工具异常怎么办？
NotchDesk 不注册第三方快捷键、不读取剪贴板内容、不修改对方设置。若某个版本仅识别物理屏或工具栏偏移，请按 `Esc` 取消框选 → 从菜单栏选**暂停镜像，使用原生截图或翻译** → 完成后选**恢复全局桌面**。

---

## 从源码编译与测试

需要 Apple Silicon Mac、macOS 15+、Xcode 16.4+，无第三方依赖，无需付费开发者账号。

```bash
# 运行默认 Xcode 测试（隐藏窗口 + 模拟指针，不接管用户桌面）
./Scripts/test.sh

# 构建并验证 Release 应用
./Scripts/build.sh

# 只读硬件、刘海尺寸、Display P3 与预计接点检查
.build/Xcode/Build/Products/Release/NotchDesk.app/Contents/MacOS/NotchDesk --check

# SwiftPM 构建与单元测试
swift test
swift build -c release
```

如需避免把构建缓存写入源码目录，可通过环境变量指定输出目录：

```bash
NOTCHDESK_DERIVED_DATA=/tmp/NotchDesk-build ./Scripts/build.sh
```

可选专项方案（不会切换主屏）：

```bash
./Scripts/test.sh --guardian    # 需先构建 Release，测试 ⌃⌥⌘Q 注册、心跳与 SIGTERM
./Scripts/test.sh --secondary   # 临时扩展虚拟副屏并验证模拟遮罩
./Scripts/test.sh --panel       # 内置屏小窗合成压力测试
./Scripts/test.sh --pipeline    # 自有合成窗口并发录屏与单次截图验证
```

更多细节见 [Docs/Architecture.md](Docs/Architecture.md)、[Docs/Verification.md](Docs/Verification.md) 与 [CONTRIBUTING.md](CONTRIBUTING.md)。

---

## 工程目录

```text
NotchDesk/
├── NotchDesk.xcodeproj/                 App、XCTest 与四个共享方案
├── Package.swift                        SwiftPM 构建描述
├── .github/workflows/ci.yml             GitHub Actions 自动化检查
├── Sources/
│   ├── DisplayBridge/                   CGVirtualDisplay 私有接口安全桥接
│   ├── DeskCore/                        坐标、刘海几何、菜单栏遮挡检测、遮罩与预览策略、偏好与帧统计
│   └── NotchDesk/
│       ├── Entry.swift / AppDelegate.swift / DesktopSession.swift
│       ├── Display/                     HiDPI 校验、主屏切换、物理刘海读取与布局还原
│       ├── Rendering/                   ScreenCaptureKit、IOSurface、Metal、Display P3 与刘海指引
│       ├── Input/                       CGEventTap、窗口/Quick Look 迁移、截图工具与快速备忘录
│       ├── Safety/                      独立守护进程、信号与休眠清理
│       └── UI/                          设置、运行面板、试运行倒计时与菜单栏
├── Tests/DeskCoreTests/                 几何、P3、隔断条、Quick Look、遮罩、交互、恢复与渲染测试
├── Scripts/                             build.sh / test.sh / sign-local.sh / MakeIcon.swift
└── Docs/                                架构说明与验证记录
```

---

## 已知边界与隐私承诺

- 仅面向**单内置屏**使用场景；接入外接屏或随航时自动暂停并恢复内置屏。
- 硬件摄像头仍物理遮挡中央区域（可通过“刘海透明隔断条”“刘海光标提示”和“将当前窗口移出刘海区”降低影响）。
- `CGVirtualDisplay` 属于私有接口，未来 macOS 主版本更新可能改变其行为。
- 当前渲染管线为 8-bit SDR（支持 `Display P3` / `sRGB`），零拷贝指捕获缓存到 Metal 纹理无需 CPU 复制，软件镜像会带来额外 GPU 与功耗开销。
- **隐私承诺**：零音频/麦克风采集、零摄像头访问、零键盘记录、零剪贴板内容读取、零网络请求与数据上传。

---

## 开源协议与致谢

本项目基于 [MIT License](LICENSE) 开源。

虚拟屏与物理屏镜像思路受 [DTW7607/MacNotchKiller · 48e92f7](https://github.com/DTW7607/MacNotchKiller/tree/48e92f7cc732f87fb1248ee031304ddecec2acd5) 启发并完全独立重写（上游未声明开源许可证，本仓库不包含任何上游源码或图片）。
