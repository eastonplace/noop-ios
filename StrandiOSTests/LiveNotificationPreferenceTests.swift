import Foundation
import XCTest
import ReceiptLiftFeature
@testable import NOOP

final class LiveNotificationPreferenceTests: XCTestCase {
    func testFreshPreferencesEnableEachBannerAndKeepKeysIndependent() throws {
        let suite = "live-notification-preferences-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(UnitPrefs.liveActivityEnabled(defaults: defaults))
        XCTAssertTrue(UnitPrefs.workoutLiveActivityEnabled(defaults: defaults))
        XCTAssertTrue(LiftLiveActivityPreference.isEnabled(in: defaults))
        defaults.set(false, forKey: UnitPrefs.liveActivityKey)
        XCTAssertFalse(UnitPrefs.liveActivityEnabled(defaults: defaults))
        XCTAssertTrue(UnitPrefs.workoutLiveActivityEnabled(defaults: defaults))
        XCTAssertTrue(LiftLiveActivityPreference.isEnabled(in: defaults))
        defaults.set(false, forKey: UnitPrefs.workoutLiveActivityKey)
        XCTAssertFalse(UnitPrefs.workoutLiveActivityEnabled(defaults: defaults))
        XCTAssertTrue(LiftLiveActivityPreference.isEnabled(in: defaults))
        defaults.set(false, forKey: LiftLiveActivityPreference.defaultsKey)
        XCTAssertFalse(LiftLiveActivityPreference.isEnabled(in: defaults))
    }

    func testWorkoutBannerSurvivesPassiveHROptOutAndDisconnection() {
        XCTAssertEqual(LiveActivityBannerPolicy.mode(connected: false, workoutIsActive: true,
            heartRateEnabled: false, workoutEnabled: true), .workout)
    }

    func testHidingWorkoutLeavesEnabledPassiveHRAvailable() {
        XCTAssertEqual(LiveActivityBannerPolicy.mode(connected: true, workoutIsActive: true,
            heartRateEnabled: true, workoutEnabled: false), .heartRate)
        XCTAssertEqual(LiveActivityBannerPolicy.mode(connected: true, workoutIsActive: false,
            heartRateEnabled: false, workoutEnabled: true), .hidden)
        XCTAssertEqual(LiveActivityBannerPolicy.mode(connected: false, workoutIsActive: true,
            heartRateEnabled: true, workoutEnabled: false), .hidden)
    }
}
