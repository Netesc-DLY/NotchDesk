# Contributing to NotchDesk

感谢参与贡献！提交 PR 前请先阅读下面的构建与安全约定。

## 开发环境

- Apple Silicon Mac（macOS 15+）
- Xcode 16.4+（Swift 6.1，工程语言模式 Swift 5）
- 无第三方依赖

## 常用命令

```bash
# SwiftPM 单元测试与 Release 构建（无需切换主屏）
swift test
swift build -c release

# Xcode 默认单元测试（使用隐藏窗口与模拟指针，不接管桌面）
./Scripts/test.sh

# Release 应用构建与验签
./Scripts/build.sh

# 只读硬件与能力检查
.build/Xcode/Build/Products/Release/NotchDesk.app/Contents/MacOS/NotchDesk --check
```

### 静态分析与 Sanitizer

```bash
xcodebuild -project NotchDesk.xcodeproj -scheme NotchDesk -destination 'platform=macOS,arch=arm64' analyze
xcodebuild -project NotchDesk.xcodeproj -scheme NotchDesk -destination 'platform=macOS,arch=arm64' -enableAddressSanitizer YES test
xcodebuild -project NotchDesk.xcodeproj -scheme NotchDesk -destination 'platform=macOS,arch=arm64' -enableThreadSanitizer YES test
```

## 安全与架构原则

1. **默认测试不接管用户桌面**：单元测试不得切换主屏、锁死系统鼠标、抓取真实屏幕或修改全局 Dock/系统设置。
2. **任何启动路径都必须可恢复**：`Guardian` 紧急退出（`⌃⌥⌘Q`）与休眠/退出清理链条必须先释放输入与画布，再注销虚拟屏。
3. **不新增隐私权限**：保持零音频、零麦克风、零摄像头、零剪贴板内容读取、零键盘记录与零网络上传。
4. **私有 API 隔离**：对 `CGVirtualDisplay` 的访问仅放在 `Sources/DisplayBridge/`，并用运行时选择子检查保护。
5. **同时兼容 Xcode 与 SwiftPM**：新增或调整源文件时，请同步检查 `NotchDesk.xcodeproj/project.pbxproj` 与 `Package.swift`。
