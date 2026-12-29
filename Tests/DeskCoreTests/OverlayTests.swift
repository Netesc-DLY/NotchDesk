import CoreGraphics
import XCTest
#if SWIFT_PACKAGE
import DeskCore
import DisplayBridge
#endif
@testable import NotchDesk

final class OverlayTests: XCTestCase {
    let virtual = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let physical = CGRect(x: 1512, y: 982, width: 1512, height: 982)

    private func evaluate(_ items: [CompanionWindow]) -> OverlayPolicy {
        OverlayPolicy.evaluate(items, desktop: virtual, panel: physical, normalLevel: 26, ceiling: 1002)
    }

    func testIDsAreExactAndHelpersBelongToCorrectFamily() {
        XCTAssertEqual(Companion(bundle: "com.tencent.xinWeChat"), .weChat)
        XCTAssertEqual(Companion(bundle: "com.tencent.xinWeChat.WeChatHelper"), .weChat)
        XCTAssertEqual(Companion(bundle: "com.tencent.flue.WeChatAppEx"), .weChat)
        XCTAssertEqual(Companion(bundle: "com.youdao.YoudaoDict"), .youdao)
        XCTAssertEqual(Companion(bundle: "com.youdao.YoudaoDict.DesktopHelper"), .youdao)
        XCTAssertEqual(Companion(bundle: "cc.ffitch.shottr"), .shottr)
        XCTAssertEqual(Companion(bundle: "com.liuliu.snipaste"), .snipaste)
        XCTAssertEqual(Companion(bundle: "pl.maketheweb.cleanshotx"), .cleanShotX)
        XCTAssertEqual(Companion(bundle: "cn.better365.iShotPro"), .iShot)
        XCTAssertEqual(Companion(bundle: "com.hezongyidev.Bob"), .bob)
        XCTAssertEqual(Companion(bundle: "com.tencent.qq"), .qq)
        XCTAssertNil(Companion(bundle: "com.tencent.xinWeChat.Example"))
        XCTAssertNil(Companion(bundle: nil))
    }

    func testWeChatAndYoudaoPairedScreensLiftOnlyOurCanvas() {
        for tool in Companion.allCases {
            let both = evaluate([.init(family: tool, frame: virtual, level: 101),
                                 .init(family: tool, frame: physical, level: 102)])
            XCTAssertEqual(both.selecting, [tool])
            XCTAssertEqual(both.coverLevel, 103)
        }
        XCTAssertEqual(evaluate([]), .idle)
    }

    func testNeverCoverOnlyPhysicalOrDifferentTools() {
        let p = CompanionWindow(family: .weChat, frame: physical, level: 200)
        let v = CompanionWindow(family: .youdao, frame: virtual, level: 200)
        XCTAssertNil(evaluate([p]).coverLevel)
        XCTAssertNil(evaluate([v]).coverLevel)
        XCTAssertNil(evaluate([p, v]).coverLevel)
        XCTAssertEqual(evaluate([p, v]).selecting, [.weChat, .youdao])
    }

    func testNoElevationForMismatchedHighLevelsOrHiddenOverlays() {
        let virtualMask = CompanionWindow(family: .youdao, frame: virtual, level: 1000)
        for level in [1002, 1100, 2147483631] {
            XCTAssertNil(evaluate([virtualMask, .init(family: .youdao, frame: physical, level: level)]).coverLevel)
        }
        XCTAssertNil(evaluate([virtualMask, .init(family: .youdao, frame: physical, level: 1000, alpha: 0)]).coverLevel)
        XCTAssertNil(evaluate([virtualMask, .init(family: .youdao, frame: physical, level: 15)]).coverLevel)
    }

    func testYoudaoMaximumLevelPairMatchesObservedDualScreenSelector() {
        let highest = Int(CGWindowLevelForKey(.maximumWindow))
        let primary = CompanionWindow(family: .youdao, frame: virtual, level: highest,
                                      ownerPID: 315, windowID: 21)
        let secondary = CompanionWindow(family: .youdao, frame: physical, level: highest,
                                        ownerPID: 315, windowID: 22)
        let both = evaluate([secondary, primary])
        XCTAssertEqual(both.coverLevel, highest)
        XCTAssertEqual(both.duplicateID, 22)
        XCTAssertEqual(both.selecting, [.youdao])
        XCTAssertNil(evaluate([primary]).coverLevel)
        XCTAssertNil(evaluate([secondary]).coverLevel)
        XCTAssertEqual(evaluate([]), .idle)
    }

    func testMaximumOrderingRequiresTwoExactWindowsFromSameYoudaoProcess() {
        let top = Int(CGWindowLevelForKey(.maximumWindow))
        let main = CompanionWindow(family: .youdao, frame: virtual, level: top, ownerPID: 91, windowID: 11)
        let bad: [CompanionWindow] = [
            .init(family: .youdao, frame: physical, level: top, ownerPID: 92, windowID: 12),
            .init(family: .youdao, frame: physical, level: top, ownerPID: 91, windowID: 11),
            .init(family: .youdao, frame: physical, level: top, alpha: 0, ownerPID: 91, windowID: 12),
            .init(family: .youdao, frame: physical.insetBy(dx: 15, dy: 12), level: top, ownerPID: 91, windowID: 12),
            .init(family: .youdao, frame: virtual.union(physical), level: top, ownerPID: 91, windowID: 12),
            .init(family: .weChat, frame: physical, level: top, ownerPID: 91, windowID: 12),
            .init(family: .youdao, frame: physical, level: top - 1, ownerPID: 91, windowID: 12)
        ]
        for candidate in bad {
            let result = evaluate([main, candidate])
            XCTAssertNil(result.coverLevel)
            XCTAssertNil(result.duplicateID)
        }
        let actual = CompanionWindow(family: .youdao, frame: physical, level: top, ownerPID: 91, windowID: 12)
        XCTAssertNil(evaluate([main, actual, .init(family: .weChat, frame: physical, level: 100)]).coverLevel)
    }

    func testYoudaoOnLeftMonitorAndUnrelatedWeChatSelectionRetainsNormalLimit() {
        let left = virtual.offsetBy(dx: -virtual.width, dy: 0)
        let top = Int(CGWindowLevelForKey(.maximumWindow))
        for tool in Companion.allCases {
            let masks = [CompanionWindow(family: tool, frame: virtual, level: top, ownerPID: 92, windowID: 12),
                         CompanionWindow(family: tool, frame: left, level: top, ownerPID: 92, windowID: 13)]
            let state = OverlayPolicy.evaluate(masks, desktop: virtual, panel: left, normalLevel: 26, ceiling: 1002)
            XCTAssertEqual(state.coverLevel, tool == .youdao ? top : nil)
            XCTAssertEqual(state.duplicateID, tool == .youdao ? 13 : nil)
        }
    }

    func testPopupToolbarAndWordLookupAreNeverRelocated() {
        for family in Companion.allCases {
            for size in [CGSize(width: 72, height: 32), CGSize(width: 690, height: 92)] {
                let rect = CGRect(origin: physical.origin, size: size)
                XCTAssertEqual(CompanionWindow(family: family, frame: rect, level: 0).migration(on: physical), .skip)
            }
            let normal = CGRect(x: 1530, y: 1050, width: 920, height: 670)
            XCTAssertEqual(CompanionWindow(family: family, frame: normal, level: 0).migration(on: physical), .standard)
            XCTAssertEqual(CompanionWindow(family: family, frame: normal, level: 3).migration(on: physical), .skip)
        }
        let card = CompanionWindow(family: .youdao, frame: CGRect(x: 1600, y: 1100, width: 520, height: 340), level: 0)
        XCTAssertEqual(card.migration(on: physical), .skip)
        XCTAssertEqual(evaluate([card]), .idle)
    }

    func testMaximizedCompanionRequiresActualWindowControls() {
        for family in Companion.allCases {
            let regular = CompanionWindow(family: family, frame: physical.insetBy(dx: 6, dy: 26), level: 0)
            XCTAssertEqual(regular.migration(on: physical), .requiresWindowControls)
            XCTAssertEqual(evaluate([regular]), .idle)
            let hidden = CompanionWindow(family: family, frame: physical, level: 0, alpha: 0)
            XCTAssertEqual(hidden.migration(on: physical), .skip)
            let overlay = CompanionWindow(family: family, frame: physical, level: 1)
            XCTAssertEqual(overlay.migration(on: physical), .skip)
        }
    }

    func testNeverLiftOverUnpairedOtherTool() {
        let mixed = evaluate([
            .init(family: .weChat, frame: physical, level: 300),
            .init(family: .weChat, frame: virtual, level: 300),
            .init(family: .youdao, frame: physical, level: 120)
        ])
        XCTAssertEqual(mixed.selecting, [.weChat, .youdao])
        XCTAssertNil(mixed.coverLevel)
    }

    func testNegativeMonitorPositionsAndOneSpanningMask() {
        let left = physical.offsetBy(dx: -3024, dy: -982)
        let overlay = CompanionWindow(family: .weChat, frame: left.union(virtual), level: 1000)
        let result = OverlayPolicy.evaluate([overlay], desktop: virtual, panel: left,
                                             normalLevel: 26, ceiling: 1002)
        XCTAssertEqual(result.coverLevel, 1001)
    }

    func testInterruptionBeforeSelectorAppearsDoesNotStealToolFocus() {
        let layout = ActiveLayout(desktopID: 1, panelID: 2, desktop: virtual, panel: physical,
                                  appKitPanel: .zero, topInset: 0)
        let observer = OverlayMonitor(layout: layout, canvasID: 42, baseLevel: 26, ceiling: 1002) { _ in }
        XCTAssertTrue(observer.preferQuietRecovery(frontmost: "com.tencent.xinWeChat", now: 1))
        XCTAssertTrue(observer.preferQuietRecovery(frontmost: "com.youdao.YoudaoDict.DesktopHelper", now: 1))
        XCTAssertFalse(observer.preferQuietRecovery(frontmost: "com.apple.finder", now: 1))
        observer.close()
        XCTAssertFalse(observer.preferQuietRecovery(frontmost: "com.tencent.xinWeChat", now: 1))
    }

    func testProtectedPointerStillKeepsNativeDragFromTopEdge() {
        var fence = PointerBoundary(rect: virtual, initial: .zero)
        XCTAssertEqual(fence.handle(.down, at: .zero, button: 0), .pass)
        for i in 0..<982 {
            XCTAssertEqual(fence.handle(.drag, at: CGPoint(x: i, y: i), button: 0), .pass)
        }
        XCTAssertEqual(fence.handle(.up, at: CGPoint(x: 1500, y: 980), button: 0), .pass)
    }

    func testNewHotCornerLayoutsPreservePairedWeChatAndYoudaoSelections() {
        let top = OverlayPolicy.maximumLevel
        for mask in 0..<16 {
            var actions = [DesktopCorner: Int]()
            for (i, corner) in DesktopCorner.allCases.enumerated() {
                actions[corner] = mask & (1 << i) == 0 ? 0 : (corner == .bottomRight ? 14 : 2)
            }
            for origin in CornerLayout(actions: actions).candidates(size: virtual.size) {
                let panel = CGRect(origin: origin, size: virtual.size)
                for tool in Companion.allCases {
                    let level = tool == .youdao ? top : 1000
                    let v = CompanionWindow(family: tool, frame: virtual, level: level, ownerPID: 82, windowID: 31)
                    let p = CompanionWindow(family: tool, frame: panel, level: level, ownerPID: 82, windowID: 32)
                    let pair = OverlayPolicy.evaluate([p, v], desktop: virtual, panel: panel,
                                                      normalLevel: 26, ceiling: 1002)
                    XCTAssertEqual(pair.coverLevel, tool == .youdao ? top : 1001)
                    XCTAssertEqual(pair.duplicateID, tool == .youdao ? 32 : nil)
                    let single = OverlayPolicy.evaluate([p], desktop: virtual, panel: panel,
                                                        normalLevel: 26, ceiling: 1002)
                    XCTAssertNil(single.coverLevel)
                    XCTAssertNil(single.duplicateID)
                }
            }
        }
    }

    func testQuickLookAndSystemPreviewPanelsAreEligibleForRescueFromCoveredPanel() {
        let previewFrame = CGRect(x: 1900, y: 1120, width: 760, height: 520)
        // Quick Look 浮窗（layer 3）及访达/打开保存面板应允许从被覆盖的物理屏迁回虚拟主屏
        XCTAssertTrue(PreviewPanelPolicy.shouldInspectWindow(
            bundle: "com.apple.quicklook.QuickLookUIService", layer: 3, alpha: 1, frame: previewFrame))
        XCTAssertTrue(PreviewPanelPolicy.shouldInspectWindow(
            bundle: "com.apple.finder", layer: 3, alpha: 1, frame: previewFrame))
        XCTAssertTrue(PreviewPanelPolicy.shouldInspectWindow(
            bundle: nil, ownerName: "QuickLookUIService", layer: 3, alpha: 1, frame: previewFrame))
        XCTAssertTrue(PreviewPanelPolicy.shouldInspectWindow(
            bundle: "com.apple.appkit.xpc.openAndSavePanelService", layer: 3, alpha: 1, frame: previewFrame))

        // 状态栏层（25）及以上、透明层、以及非 QuickLook 的高层浮窗不得迁移
        XCTAssertFalse(PreviewPanelPolicy.shouldInspectWindow(
            bundle: "com.apple.finder", layer: 25, alpha: 1, frame: previewFrame))
        XCTAssertFalse(PreviewPanelPolicy.shouldInspectWindow(
            bundle: "com.apple.quicklook.QuickLookUIService", layer: 3, alpha: 0, frame: previewFrame))
        XCTAssertFalse(PreviewPanelPolicy.shouldInspectWindow(
            bundle: "com.tencent.xinWeChat", layer: 3, alpha: 1, frame: previewFrame))

        // AX subrole 判定：QuickLook 支持 Floating/Dialog/Unknown，普通应用仍放行 Standard/Floating/Dialog
        XCTAssertTrue(PreviewPanelPolicy.allowsSubrole("Quick Look", bundle: "com.apple.finder"))
        XCTAssertTrue(PreviewPanelPolicy.allowsSubrole("AXQuickLook", bundle: "com.apple.finder"))
        XCTAssertTrue(PreviewPanelPolicy.allowsSubrole("AXFloatingWindow", bundle: "com.apple.finder"))
        XCTAssertTrue(PreviewPanelPolicy.allowsSubrole("AXUnknown", bundle: "com.apple.quicklook.QuickLookUIService"))
        XCTAssertTrue(PreviewPanelPolicy.allowsSubrole(nil, bundle: nil, ownerName: "QuickLookUIService"))
        XCTAssertFalse(PreviewPanelPolicy.allowsSubrole("AXUnknown", bundle: "com.tencent.xinWeChat"))
        XCTAssertFalse(PreviewPanelPolicy.allowsSubrole(nil, bundle: "com.tencent.xinWeChat"))
        XCTAssertTrue(PreviewPanelPolicy.allowsSubrole("AXStandardWindow", bundle: "com.apple.Preview"))
    }
}
