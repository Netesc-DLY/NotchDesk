# 实现与安全边界

## 1. 创建一块 2× 主屏

`Sources/DisplayBridge/CGVirtualDisplayPrivate.h` 描述在 macOS 15 上核对过的私有接口。`DisplayBridge.m` 使用 `NSClassFromString`、选择子检查、带类型的 Objective-C 消息和 ARC。Swift 通过 `NotchDesk-Bridging-Header.h` 导入窄接口 `NDVirtualScreen`。SwiftPM 使用 Clang 模块 `DisplayBridge`，两种构建复用实现。

目标机的描述符上限是 3024 × 1964 像素，`CGVirtualDisplaySettings.hiDPI = 1`，模式尺寸是 1512 × 982 点。分辨率、物理毫米尺寸及最高刷新率均从内置屏读取。每个虚拟屏有独立的非零序列号。模式注册后再次检查在线列表、活动状态、缩放、像素和刷新率。系统把刷新率报告为 0 时视为未知。应用按 120 或 60 Hz 建立虚拟模式，让采集跟随真实更新。相关参数可对照 [Chromium 的虚拟显示器测试实现](https://chromium.googlesource.com/chromium/src/%2B/HEAD/ui/display/mac/test/virtual_display_util_mac.mm)。

真正切主屏前先检查权限、Metal 管线、独立守护进程及未锁定的事件监视器。再通过 `SCScreenshotManager.captureSampleBuffer` 只取虚拟屏的一帧，在内存中验证 IOSurface 和离屏 GPU 绘制。不会写图片文件。

`DesktopLayout` 在同一个 CoreGraphics 事务里请求虚拟屏 `(0, 0)`，内置屏优先接到空闲触发角。例如右上角空闲时，14 英寸默认模式选用 `(1512, -982)`。系统可能[调整申请的坐标](https://developer.apple.com/documentation/coregraphics/cgconfiguredisplayorigin%28_%3A_%3A_%3A_%3A%29)，必要时改用 8 点短边，再按触发角设置选择相邻边。只提交 `.forAppOnly`，不写永久布局。随后回读 `CGMainDisplayID()`、两块屏的实际边界、镜像状态、模式及 AppKit 屏幕位置，拒绝重叠或身份错配。顶部可用空间连续稳定后，用不显示的标准标题栏窗口分别检查屏幕两侧。

### 触发角与快速备忘录

应用通过 CFPreferences 只读 Dock 的四项触发角动作。Sequoia 上本机的快速备忘录动作为 14，未报告右下角偏好时仍保守地避开该角。先选空闲角，其次选择其他已配置的角，最后才考虑快速备忘录。若 WindowServer 把屏幕吸附到快速备忘录所在位置，就尝试下一种布局。实际接点以读取的两块屏幕边界为准。不会改 Dock 偏好或重启 Dock。

运行中，QuickNoteCheck 复用 400 毫秒健康检查已有的光标位置。只有指针停在明确设置为快速备忘录的角上、没有按住鼠标且没有工具框选时，才异步检查系统浮窗。只匹配 LinkedNotesUIService 的非透明正层级窗口，确认它靠近虚拟主屏的目标角，排除物理副本。每次停留最多三次，移开、暂停或退出时取消未完成的检查。识别依据是本机 254 × 254 点的系统浮窗，允许尺寸变化。没有额外截图，也不读取笔记。系统更新后可能无法识别，所以未找到时只提示“未确认”。这个诊断不会替用户触发系统动作。

## 2. 三种坐标

| 场景 | 单位与原点 | 处理 |
| --- | --- | --- |
| CGDisplayBounds、CGEvent、AXPosition | 主屏左上角，逻辑点，向下为正 | 所有指针和窗口迁移计算都在这里完成 |
| NSScreen.frame、NSWindow | 主屏左下角，逻辑点，向上为正 | `appKitY = 主屏高度 - quartzRect.maxY`，画布直接用 `screen.frame` |
| ScreenCaptureKit、Metal | backing 像素 | 3024 × 1964，片元坐标直接读源纹理，无缩放或上下翻转 |

全屏画布是 `.borderless`、不可成为 key/main 的 `PanelWindow`。它仅对自己的 [constrainFrameRect](https://developer.apple.com/documentation/appkit/nswindow/constrainframerect%28_%3Ato%3A%29) 放宽约束。层级高于菜单栏和状态栏，忽略鼠标事件并跨 Space 显示。内置屏的 [visibleFrame](https://developer.apple.com/documentation/appkit/nsscreen/visibleframe) 会排除刘海两侧，因此它只用于判断虚拟屏菜单栏预留。控件、标题栏和焦点仍由目标应用决定。

## 3. 抓帧和 GPU

```text
虚拟屏的 WindowServer 合成画面
  → 按 displayID 创建的 SCContentFilter
  → SCStream，BGRA8、SDR、光标可见、无音频
  → CMSampleBuffer → CVPixelBuffer → IOSurface
  → CVMetalTextureCache → MTLTexture
  → 全屏三角形 → 内置屏 MTKView
```

- 过滤器按虚拟屏 ID 建立，包含整个虚拟桌面和菜单栏。找不到目标时终止。只绘制带图像的完整帧或有效开始帧。空白、停止、GPU 失败立即进入恢复路径。`.suspended` 允许 350 毫秒恢复，重复通知不会续期，迟到的回调无法中断新一轮会话。参见 [Apple 的 ScreenCaptureKit 示例](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos)。
- 抓帧队列深度为 4。[minimumFrameInterval](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/minimumframeinterval) 通常为 `.zero`。`MTKView` 暂停自己的定时绘制，有新帧时才投递。采集回调在单个待绘位置更新图像引用。独立渲染队列完成 [nextDrawable()](https://developer.apple.com/documentation/quartzcore/cametallayer/nextdrawable%28%29) 的等待后才取最新样本。稳态绘制无需等待 AppKit 主线程。
- 最多两条 GPU 命令在途。GPU 完成就释放提交名额，呈现回调负责确认首帧、统计和识别跳帧。若静止桌面的最后一帧被跳过且没有更新的输入，最多补交三次。首帧确认呈现后，窗口和图层才设成不透明，鼠标边界才启用。
- 低延迟模式默认使用两个 drawable 并关闭 `displaySyncEnabled`。遇到撕裂可改为垂直同步和三个 drawable。物理屏以有效的 [presentedTime](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime) 统计送显，跳过的画面不计入。菜单打开时读取环形缓存中最近两秒的时间戳，没有每帧刷新的状态栏文字。
- [CVMetalTextureCacheCreateTextureFromImage](https://developer.apple.com/documentation/corevideo/cvmetaltexturecachecreatetexturefromimage%28_%3A_%3A_%3A_%3A_%3A_%3A_%3A_%3A_%3A%29) 创建纹理后检查 IOSurface ID。命令缓冲完成回调持有 CVPixelBuffer、IOSurface 和 CVMetalTexture，避免缓冲池过早复用。只有测试会写合成像素和读回 GPU 输出。
- 没有新内容的静态桌面可持续空闲。若已提交新内容但超过 2.5 秒未呈现，或指针连续运动超过约 4 秒而无画面更新，会停止镜像。两个阈值用于保护可操作性，并非延迟指标。

### 速率与空闲状态

自动模式用内置屏支持的 120 或 60 Hz 创建虚拟桌面。120 Hz 模式下，低电量模式、较高或严重热压力会将 minimumFrameInterval 改为 1/60 秒。退出这些状态恢复为零。两秒复核一次，使用原流的 [updateConfiguration](https://developer.apple.com/videos/play/wwdc2022/10155/) 更新配置，全程保持屏幕 ID、窗口和指针位置。串行处理配置请求，失败时仍使用原来的采集速率，30 秒后可重试。固定 120 Hz 和 60 Hz 不自动调整。

系统将[无画面变化](https://developer.apple.com/documentation/screencapturekit/scframestatus/idle)和[更新暂停](https://developer.apple.com/documentation/screencapturekit/scframestatus/suspended)区分为两种状态。已收到有效画面后，如果暂停后回到了空闲，撤销短暂停顿的超时检查并保留当前图像。空闲通知从不充当首帧，不增加帧计数。持续暂停、空白或停止仍走恢复路径。

## 4. 窗口与输入

主屏变化并不保证所有应用立即重放窗口。`WindowGatherer` 在串行后台队列检查当前空间可见、中心仍在物理屏的常规窗口，仅对可设置位置的非最小化、非全屏 AX 标准窗口尝试平移。每个 AX 请求设置短超时。启动、前台应用或 Space 变化时触发，运行中每两秒复查。鼠标按住时暂停，避免和拖动竞争。不强行改变应用尺寸或全屏状态。

[CGEventTap](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate%28tap%3Aplace%3Aoptions%3Aeventsofinterest%3Acallback%3Auserinfo%3A%29) 位于登录会话，主 RunLoop 的 common modes 处理移动、拖动、按下、抬起和滚轮。矩形内事件原样交给系统。越界时对 Quartz 逻辑点钳制并同步光标，保留 `y = 0`。越界按下与其拖拽、抬起成对丢弃。屏内开始的拖动即使越界，也会将释放事件送回边界。触控板手势不重放。没有全局键盘事件采集。

## 5. 微信截图与网易有道翻译

检查过本机微信 4.2.1 和网易有道翻译 11.3.30 的应用标识。主进程与辅助进程的对应关系见 `DeskCore/OverlayPolicy.swift`。不监听这两个工具的键盘事件，不注册或重放截图快捷键，不检查窗口标题和聊天文字，不访问剪贴板内容。没有向外发送图像或文本的代码。

1. `OverlayMonitor` 从进程的 Bundle ID 确定所属应用。没有目标应用时关闭轮询。有道运行期间，后台队列约每 65 毫秒比较一次可见窗口的 ID 序列，只有微信时约为 160 毫秒。序列变化时检查几何信息。静止时约 1.2 秒复核一次，框选期间约 0.32 秒复核一次。应用切换和进程变化会触发提前检查。
2. 以 Quartz 逻辑点计算窗口和两块屏的交集。候选遮罩必须非透明、在普通窗口之上，覆盖相应屏幕至少 92% 宽和 88% 高。普通层级的最大化聊天窗口移动前必须通过 AX 窗口按钮检查。取词小窗、翻译卡片和浮动工具条不会因屏幕迁移而被批量搬动。
3. 只有同一工具的遮罩同时覆盖虚拟屏与物理屏，且物理屏没有其他未配对的目标遮罩，才考虑调高自己的画布层级。若物理遮罩已低于画布则无需操作。常规提升的上界为 `screenSaver + 2`。撤销选区后恢复原层级。不改动第三方窗口的遮罩、层级或焦点，也不依赖 [NSWindow.SharingType.none](https://developer.apple.com/documentation/appkit/nswindow/sharingtype-swift.enum/none) 隐藏窗口。
4. 网易有道翻译 11.3.30 把两份全屏遮罩都放在应用允许的[最高窗口层级](https://developer.apple.com/documentation/coregraphics/cgwindowlevelkey/maximumwindow)。只有两个不同窗口属于同一有道进程、同时处于这个层级、各自四边与一块屏的边界相差不超过 2 点，且两块屏没有其他工具的全屏选区时，画布才进入同一层，调用 [orderFrontRegardless()](https://developer.apple.com/documentation/appkit/nswindow/orderfrontregardless%28%29) 将自己排到物理屏副本前面。若有道重新置顶旧遮罩，比较窗口顺序后恢复显示。任一遮罩消失就退出最高层。
5. 框选期间暂停自动迁移，暂时不以单纯指针运动判断画面卡死。帧呈现超时、紧急键、心跳与输入边界仍生效。工具处于前台、选区仍在或刚消失一秒内，若抓帧中断或呈现卡住，优先静默恢复单屏。手动暂停也走同一恢复路径，保留指针局部坐标，不自动重启镜像。

这套识别依赖进程标识、窗口层级和几何位置。它无法改变第三方工具自己的屏幕枚举或强制对方选择虚拟主屏。只在物理屏打开、独占截屏、受保护内容、更新后的进程标识或窗口行为均可能需要使用菜单中的单屏回退。

## 6. 安全退出

1. `GuardianLink` 以同一可执行文件启动独立进程。子进程向 Carbon 注册 ⌃⌥⌘Q，并通过匿名管道与主线程双向交换心跳。若注册失败或按键冲突，启动在切屏前中止。
2. 紧急键立即向父进程发送 SIGTERM。连续 5 秒缺失心跳也走相同路径。再过 2 秒仍未响应时才使用 SIGKILL。每次发送信号前核对父子关系和同一可执行文件的设备号、inode，命令行不能传任意 PID。主进程也检查子进程，守护失联会主动恢复。
3. `Lifetime` 使用 DispatchSourceSignal 处理 SIGTERM、SIGINT 和 SIGHUP，监听系统休眠、显示器睡眠、切换登录会话及关机。AppKit 的退出回调也调用同一套清理。主线程操作有会话编号保护，迟到的帧或流错误不会误关下一轮会话。
4. 撤销迁移任务和鼠标限制，隐藏画布，异步停止流，显式恢复内置屏原点，释放私有显示对象并还原光标。即使还原事务失败也会注销虚拟屏。最后才解除守护。Sequoia 可能对已注销 ID 的 `CGDisplayIsOnline` 返回 -1，因此用 `CGGetOnlineDisplayList` 核验。若仍残留，程序会退出以结束仅限应用的显示配置。
5. 强杀、崩溃等状况无法执行 Swift 清理。此时依靠进程销毁释放临时显示对象和仅限应用的配置。WindowServer 或系统级故障不在进程的控制范围内。

### 试运行与恢复

首帧呈现并成功启用鼠标保护后开始 15 秒倒计时。主屏下方的[非激活式面板](https://developer.apple.com/documentation/appkit/nswindow/stylemask-swift.struct/nonactivatingpanel)不接收键盘焦点，提供“立即恢复”和“继续使用”。菜单栏和运行面板调用同一套动作。只有会话仍在运行且未过单调时钟截止时间才可取消倒计时。保留时不重建流和屏幕，旧回调受会话代次和倒计时状态双重约束。暂停试运行后再恢复会重新计时。

常规运行时，隐藏或最小化面板会撤销界面刷新计时器。菜单打开时从环形缓冲读取数据，运行面板可见时每秒更新。启动时只通过 UserDefaults 读取刷新率、低延迟和自动移入普通窗口三个偏好，不恢复镜像、权限、试运行、窗口或指针状态。

## 7. Info.plist 和隐私

`Resources/Info.plist` 使用固定标识 `local.NotchDesk`、最低系统 15.0、`NSHighResolutionCapable` 和 `LSUIElement`。应用采用本地签名，不开启 App Sandbox，无需管理员权限、系统扩展或关闭 SIP。Xcode Release 启用 Hardened Runtime。

| 系统权限 | 检查与请求 | 用途 |
| --- | --- | --- |
| 录屏与系统录音 | `CGPreflightScreenCaptureAccess` / `CGRequestScreenCaptureAccess` | 通过 ScreenCaptureKit 读取虚拟桌面 |
| 辅助功能 | `AXIsProcessTrusted` / `AXIsProcessTrustedWithOptions` | 移动残留普通窗口、安装主动鼠标事件监视器 |
| 输入监控 | 仅系统另有要求时在设置中启用 | 鼠标事件监视器创建失败时排查 |

## 8. 2.1.0 – 2.2.1 增量架构说明

### 广色域与缓存管理（2.1.0）

- `CapturePlan`、`MetalPipe` 与 `MirrorCanvas` 端到端支持 `Display P3` / `sRGB` 切换，通过 `screen.canRepresent(.p3)` 检测硬件能力并在广色域内置屏上默认采用 `Display P3`，同时兼容读取旧版 `v1` 偏好字典。
- `MetalPipe` 每编码 120 帧调用一次 `CVMetalTextureCacheFlush(cache, 0)`，避免长时间运行累积未释放的 IOSurface 映射。
- `FrameMeter` 环形缓冲扩容至 `512` 槽位，并在运行面板公开 `coalesced` 合并帧数与空闲状态。
- `DesktopSession` 直接订阅 `NSProcessInfoPowerStateDidChange` 和 `ProcessInfo.thermalStateDidChangeNotification`，在“自动”刷新率模式下即时调整采集上限；运行中检测到外接屏或随航接入时静默暂停并恢复内置屏。

### 物理刘海几何、透明隔断条与遮挡检测（2.1.0 – 2.2.0）

- `Panel.detectNotch` 在切换主屏前读取真实内置屏的 `safeAreaInsets.top`、`auxiliaryTopLeftArea`、`auxiliaryTopRightArea`（14 寸默认 `1512 × 982` 实测左翼 `663 pt`、刘海 `185 × 32 pt`、右翼 `664 pt`）。
- `MirrorCanvas` 在物理刘海下缘挂载极细 `CAShapeLayer` 指引条，仅当光标进入摄像头遮挡区时淡入，零额外着色器开销。
- `AppDelegate` 维护可选的透明 `NSStatusItem`（`autosaveName = "NotchDesk.NotchSpacer"`），宽度为 `ceil(notch.width + spacerPadding)`，支持 `0 / 12 / 20 / 32 pt` 安全边距与 8 秒半透明定位高亮。
- `NotchGeometry.menuBarOcclusion` 仅基于层 `25` 窗口元数据（无像素、无标题）每 2 秒检查是否有第三方状态栏图标落入物理刘海区，同时排除自身隔断条窗口 ID。
- 统一处理 Dock 未显式写入右下角偏好时的默认快速备忘录（`14`），并读取 `wvous-*-modifier` 修饰键。

### 截图工具扩展与 Quick Look 浮窗救回（2.1.0 – 2.2.1）

- `Companion` 在微信、网易有道翻译之外补充 `Shottr`、`Snipaste`、`CleanShot X`、`iShot`、`Bob`、`QQ` 的 Bundle ID 识别；普通遮罩配对逻辑保持不变，仅网易有道翻译启用最高层同层排序。
- `PreviewPanelPolicy` 覆盖 `com.apple.finder`、`com.apple.quicklook.QuickLookUIService`、`com.apple.quicklook.ui.helper` 与 `com.apple.appkit.xpc.openAndSavePanelService` 的 `layer 0...24` 浮窗/预览/打开保存面板（及非伴随应用的 `layer 0` `AXFloatingWindow`/`AXDialog`）。`DesktopSession` 每 `400 ms` 执行零 AX IPC 的 `hasCandidateOnPanel()` 扫描，命中时立即触发 `WindowGatherer` 迁回可见虚拟主屏。

授权由系统 TCC 管理。Info.plist 中不依赖未经文档确认的录屏或辅助功能用途键。屏幕录制只在用户启动镜像后使用，不采集麦克风或系统音频，也没有添加摄像头、麦克风权限描述。Apple 的录屏状态标记或周期性授权提示会按系统策略显示。参见 [Apple 关于录屏授权的说明](https://support.apple.com/zh-cn/guide/mac-help/mchld6aa7d23/mac)和 [macOS 隐私与事件权限](https://developer.apple.com/videos/play/wwdc2019/701/)。
