# Changelog

All notable changes to NotchDesk are documented in this file.

## [2.2.3] - 2026-12-29

### Fixed
- **Live-reproduced Finder Quick Look (Spacebar preview) bug**: on macOS 15, Finder opens `QLPreviewPanel` on the covered physical display (`layer == 3`) with `kAXSubroleAttribute = "Quick Look"` (not `AXFloatingWindow`/`AXDialog`). `PreviewPanelPolicy.allowsSubrole` now matches `"Quick Look"` / `"quicklook"` variants, and `WindowGatherer` filters strictly for `kAXRoleAttribute == kAXWindowRole` to skip `AXScrollArea` entries. Verified live via AX move (`settable=true`, `rc=0`) rescuing the panel from the physical display to the virtual main display.

## [2.2.2] - 2026-12-29

### Fixed
- **False-positive “持续收到操作或新帧，但画面未更新，已停止镜像” disconnects**:
  - After the first real scanout frame, if macOS Sequoia / ProMotion reports `MTLDrawable.presentedTime == 0` across all 3 quick retries (common with `displaySyncEnabled = false` and coalesced drawables), `Submission` now calls `FrameHealth.acknowledgeDelivery` so latency/FPS metrics remain honest while the healthy session is not killed.
  - `StreamSink` now forwards `.idle` heartbeats (once an image has been received) to `FrameHealth.streamIdle`, suppressing false-positive `motionWithoutFrames` kills when moving the pointer over a genuinely static desktop.
  - Tuned production stall thresholds to `5.0 s` pending / `8.0 s` motion (while keeping unit-test defaults strict at `2.5 s` / `4.0 s`), and added distinct diagnostic messages + `os.Logger` context (`reason`, `submitted`, `presented`).

## [2.2.1] - 2026-12-29

### Fixed
- **Quick Look (Spacebar preview) & Finder floating panels** (`PreviewPanelPolicy`, `WindowGatherer`): rescued `com.apple.finder`, `com.apple.quicklook.QuickLookUIService`, `com.apple.quicklook.ui.helper`, and `com.apple.appkit.xpc.openAndSavePanelService` floating/dialog panels (`layer 0...24`) from the covered physical display back to the virtual main display within ≤400 ms via metadata-gated `hasCandidateOnPanel()` checks.
- Also allows migrating `level == 0` `AXFloatingWindow` / `AXDialog` panels for non-companion apps while keeping companion small popups/toolbars untouched.

### Docs
- Brought `README.md`, `Docs/Architecture.md`, and `Docs/Verification.md` fully up to date for 2.2.1 GitHub publishing, including Quick Look troubleshooting and real-world notch photo notes.

## [2.2.0] - 2026-12-29

### Added
- **Transparent Notch Spacer (`NSStatusItem`)**: configurable menu bar spacer matching the built-in physical notch width plus selectable safety padding (`0 / 12 / 20 / 32 pt`), persisted across relaunches via `autosaveName = "NotchDesk.NotchSpacer"`.
- **8-second visual highlight helper**: clicking the spacer or the `高亮 8 秒` button / menu item briefly renders a translucent `⌘ 拖到刘海正中` pill so users can place the invisible spacer accurately.
- **Live menu bar occlusion detection**: metadata-only check on layer `25` window bounds (no pixels or titles) reports how many third-party status items overlap the physical notch and whether the spacer is aligned.
- Documented the real-world digital-screenshot vs physical-eye notch occlusion finding and the open-source `Ice` second-row fallback in `README.md`.

## [2.1.0] - 2026-12-29

### Added
- **Display P3 wide-gamut pipeline** (`SCStreamConfiguration`, `CAMetalLayer`, and `MTKView`) with selectable `Display P3` / `sRGB` mode, defaulting to `Display P3` on wide-gamut built-in displays and persisting safely alongside legacy v1 preferences.
- **Physical notch geometry & ergonomics** (`NotchGeometry`): reads `safeAreaInsets.top`, `auxiliaryTopLeftArea`, and `auxiliaryTopRightArea` before primary-display switching (e.g., 14" MacBook Pro `663 pt` left wing / `185 pt` notch / `664 pt` right wing).
- **Subtle notch pointer guide**: lightweight `CAShapeLayer` bar under the physical camera housing that fades in only when the cursor enters the occluded area (toggleable in settings).
- **One-click notch clearance**: `将当前窗口移出刘海区` menu action nudges a notch-obscured standard foreground window down to `y = notchHeight` via Accessibility.
- **Graceful external display / Sidecar auto-pause**: attaching an external monitor or Sidecar pauses mirroring and restores the built-in display instead of reporting a hard error.
- **Expanded screenshot & translation compatibility**: added Shottr, Snipaste, CleanShot X, iShot, Bob, and QQ alongside WeChat and Youdao Dictionary.
- **Immediate power & thermal reaction**: subscribes directly to `NSProcessInfoPowerStateDidChange` and `ProcessInfo.thermalStateDidChangeNotification` in Automatic refresh mode.
- **Frame coalescing readout**: expanded `FrameMeter` ring buffer to `512` entries and exposed `coalesced` frame count in the dashboard.
- **Open-source readiness**: added MIT `LICENSE`, `CONTRIBUTING.md`, GitHub Actions CI workflow (`.github/workflows/ci.yml`), and `Scripts/sign-local.sh` helper.

### Fixed
- Unified implicit default bottom-right Quick Note corner (`14`) handling across `CornerLayout`, `QuickNoteCheck`, `PanelModel.quickNote`, and `--check`.
- Added periodic `CVMetalTextureCacheFlush` (every 120 encoded frames) in `MetalPipe` to avoid retaining unused IOSurface mappings during long sessions.
- Read Dock hot-corner modifier keys (`wvous-*-modifier`) in `DockCorners.read()`.
- Added defensive `CFGetTypeID` validation before casting `AXUIElement` in `WindowGatherer.nudgeFrontmostBelowNotch()`.

## [2.0.0] - 2026-12-22

- Automatic 120/60 Hz capture throttling under Low Power Mode or serious/critical thermal states without recreating the virtual display.
- Non-activating 15-second trial bar with direct `继续使用` and `立即恢复` actions.
- Persistent display preferences (`refresh`, `lowLatency`, `gatherWindows`).
- Idle-after-brief-suspension recovery fix in `StreamSink`.
- Live Quick Note thumbnail window detection (`QuickNoteCheck`) and running dashboard.

## [1.2.2] - 2026-12-21

- Hot-corner layout avoidance to preserve Quick Note and configured Dock corners.

## [1.2.1] - 2026-12-21

- Same-layer ordering fix for Youdao Dictionary 11.3.30 maximum-level dual-screen selection overlays.

## [1.2.0] - 2026-12-21

- Low-latency double-buffered `CAMetalLayer` presentation and running metrics dashboard.

## [1.1.0] - 2026-12-21

- Moved frame presentation off the main thread onto a dedicated render queue.

## [1.0.0] - 2026-12-21

- Initial macOS 15 Apple Silicon release using `CGVirtualDisplay`, `ScreenCaptureKit`, `IOSurface` zero-copy Metal rendering, `CGEventTap` pointer fence, and independent `Guardian` watchdog.
