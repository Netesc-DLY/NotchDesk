import Foundation
import XCTest
#if SWIFT_PACKAGE
import DeskCore
#endif
@testable import NotchDesk

final class DisplayOptionsTests: XCTestCase {
    func testAutomaticDefaultsAndPhysicalRefreshLimits() {
        let options = DesktopOptions()
        XCTAssertEqual(options.refresh, .automatic)
        XCTAssertTrue(options.lowLatency)
        XCTAssertTrue(options.gatherWindows)
        XCTAssertEqual(options.colorSpace, .displayP3)
        XCTAssertTrue(options.notchGuide)
        XCTAssertTrue(options.notchSpacer)
        XCTAssertEqual(options.spacerPadding, 20)
        for mode in RefreshChoice.allCases {
            for hz in [0, 60, 90, 119] {
                XCTAssertEqual(mode.mode(maxFPS: hz), 60)
                XCTAssertEqual(mode.capture(mode: 60, powerSaving: false), 60)
                XCTAssertEqual(mode.capture(mode: 60, powerSaving: true), 60)
            }
        }
        XCTAssertEqual(RefreshChoice.automatic.mode(maxFPS: 120), 120)
        XCTAssertEqual(RefreshChoice.automatic.capture(mode: 120, powerSaving: true), 60)
        XCTAssertEqual(RefreshChoice.automatic.capture(mode: 120, powerSaving: false), 120)
        XCTAssertEqual(RefreshChoice.high.capture(mode: 120, powerSaving: true), 120)
        XCTAssertEqual(RefreshChoice.standard.mode(maxFPS: 120), 60)
    }

    func testSingleConfigurationChangeInFlightAndStaleCallbacks() {
        var rate = RateControl(initial: 120)
        XCTAssertFalse(rate.request(120, at: 0))
        XCTAssertTrue(rate.request(60, at: 0))
        XCTAssertFalse(rate.request(60, at: 1))
        XCTAssertFalse(rate.request(120, at: 2))
        rate.finish(120, success: true, at: 2)
        XCTAssertEqual(rate.updating, 60)
        XCTAssertEqual(rate.applied, 120)
        rate.finish(60, success: true, at: 3)
        XCTAssertEqual(rate.applied, 60)
        XCTAssertTrue(rate.request(120, at: 4))
        rate.finish(120, success: true, at: 4)
        XCTAssertNil(rate.updating)
        XCTAssertEqual(rate.applied, 120)
        XCTAssertFalse(rate.failed)
    }

    func testFailedEnergyChangeKeepsPreviousStreamAndThrottlesRetry() {
        var rate = RateControl(initial: 120)
        XCTAssertTrue(rate.request(60, at: 1))
        rate.finish(60, success: false, at: 2)
        XCTAssertTrue(rate.failed)
        XCTAssertEqual(rate.applied, 120)
        XCTAssertFalse(rate.request(60, at: 31.99))
        XCTAssertTrue(rate.request(60, at: 32))
        rate.finish(60, success: false, at: 33)
        XCTAssertFalse(rate.request(120, at: 34))
        XCTAssertFalse(rate.failed)
        XCTAssertTrue(rate.request(60, at: 35))
        rate.finish(60, success: true, at: 36)
        XCTAssertEqual(rate.applied, 60)
    }

    func testTrialStartsAtFirstPresentationAndCannotBeKeptAfterExpiration() {
        var trial = TrialWindow()
        XCTAssertNil(trial.remaining(at: 0))
        XCTAssertFalse(trial.keep(at: 1))
        trial.start(at: 123.5)
        XCTAssertEqual(trial.remaining(at: 123.5), 15)
        XCTAssertEqual(trial.remaining(at: 124.5), 14)
        XCTAssertEqual(trial.remaining(at: 138.49), 1)
        XCTAssertEqual(trial.remaining(at: 138.5), 0)
        XCTAssertFalse(trial.keep(at: 138.5))
        XCTAssertTrue(trial.running)
        trial.clear()
        XCTAssertFalse(trial.running)
        XCTAssertNil(trial.remaining(at: 200))
    }

    func testKeepCancelsCountdownOnceAndRecoveryInvalidatesOldSession() throws {
        var session = SessionState()
        var trial = TrialWindow()
        let first = try XCTUnwrap(session.begin())
        XCTAssertTrue(session.activate(first))
        trial.start(at: 0)
        XCTAssertTrue(trial.keep(at: 14.99))
        XCTAssertFalse(trial.keep(at: 14.99))
        XCTAssertNil(trial.remaining(at: 15))
        XCTAssertFalse(trial.running)
        XCTAssertTrue(session.accepts(first))
        XCTAssertTrue(session.beginRecovery())
        session.finishRecovery()
        let second = try XCTUnwrap(session.begin())
        XCTAssertTrue(session.activate(second))
        trial.start(at: 15.1)
        XCTAssertFalse(session.accepts(first) && trial.running)
        XCTAssertEqual(trial.remaining(at: 15.2), 15)
    }

    @MainActor func testSettingsRoundTripNeverRestartsDesktopOrOverridesStoredMode() throws {
        let suite = "local.NotchDeskTests.\(UUID().uuidString)"
        let storage = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { storage.removePersistentDomain(forName: suite) }
        let model = PanelModel(defaults: storage)
        model.supports120 = true
        model.canStart = true
        model.selectedRefresh = .high
        model.options.lowLatency = false
        model.options.gatherWindows = false
        model.paused = "已暂停"
        model.allowedAX = true
        model.allowedScreen = true
        model.progress = "准备中"
        let reopened = PanelModel(defaults: storage)
        XCTAssertNil(reopened.paused)
        XCTAssertNil(reopened.progress)
        XCTAssertNil(reopened.live)
        XCTAssertFalse(reopened.unlocked)
        reopened.canStart = true
        reopened.supports120 = false
        XCTAssertEqual(reopened.selectedRefresh, .standard)
        XCTAssertEqual(reopened.hz, 60)
        reopened.selectedRefresh = .standard
        reopened.supports120 = true
        XCTAssertEqual(reopened.selectedRefresh, .high)
        XCTAssertEqual(reopened.hz, 120)
        XCTAssertEqual(reopened.options, DesktopOptions(refresh: .high, lowLatency: false, gatherWindows: false))
        let values = try XCTUnwrap(storage.persistentDomain(forName: suite))
        XCTAssertEqual(values.keys.count, 1)
        let fields = try XCTUnwrap(values.values.first as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["refresh", "lowLatency", "gatherWindows", "colorSpace", "notchGuide", "notchSpacer", "spacerPadding"])
    }

    func testLegacyV1PreferencesDefaultNewFieldsSafely() throws {
        let suite = "local.NotchDeskTests.\(UUID().uuidString)"
        let storage = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { storage.removePersistentDomain(forName: suite) }
        storage.set(["refresh": 60, "lowLatency": false, "gatherWindows": true], forKey: "NotchDesk.displayOptions.v1")
        let loaded = DesktopOptions.read(storage)
        XCTAssertEqual(loaded.refresh, .standard)
        XCTAssertFalse(loaded.lowLatency)
        XCTAssertTrue(loaded.gatherWindows)
        XCTAssertEqual(loaded.colorSpace, .displayP3)
        XCTAssertTrue(loaded.notchGuide)
        XCTAssertTrue(loaded.notchSpacer)
        XCTAssertEqual(loaded.spacerPadding, 20)
    }

    func testUnknownOrMalformedSettingsUseSafeDefaults() throws {
        let suite = "local.NotchDeskTests.\(UUID().uuidString)"
        let storage = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { storage.removePersistentDomain(forName: suite) }
        for record: Any in ["damaged", ["refresh": 144, "gatherWindows": "no", "lowLatency": ["bad"], "colorSpace": 99, "notchGuide": "yes", "notchSpacer": 1, "spacerPadding": 999]] {
            storage.set(record, forKey: "NotchDesk.displayOptions.v1")
            XCTAssertEqual(DesktopOptions.read(storage), DesktopOptions())
        }
    }
}
