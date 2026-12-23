import Foundation
import Testing
@testable import Koma

@MainActor
struct ReverseGeocodePolicyTests {
    @Test func backgroundRequiresRunningLiveActivity() {
        #expect(!shouldLookup(inBackground: true, hasLiveActivity: false, elapsed: nil, distance: 0))
        #expect(!shouldLookup(inBackground: true, hasLiveActivity: false, elapsed: 120, distance: 300))
        #expect(shouldLookup(inBackground: true, hasLiveActivity: true, elapsed: nil, distance: 0))
    }

    @Test func subsequentBackgroundLookupRequiresMovementAndElapsedTime() {
        #expect(!shouldLookup(inBackground: true, hasLiveActivity: true, elapsed: 600, distance: 0))
        #expect(!shouldLookup(inBackground: true, hasLiveActivity: true, elapsed: 120, distance: 299))
        #expect(!shouldLookup(inBackground: true, hasLiveActivity: true, elapsed: 119, distance: 300))
        #expect(shouldLookup(inBackground: true, hasLiveActivity: true, elapsed: 120, distance: 300))
    }

    @Test func foregroundLookupUsesExistingRefreshThresholdsWithoutLiveActivity() {
        #expect(shouldLookup(inBackground: false, hasLiveActivity: false, elapsed: nil, distance: 0))
        #expect(!shouldLookup(inBackground: false, hasLiveActivity: false, elapsed: 59, distance: 74))
        #expect(shouldLookup(inBackground: false, hasLiveActivity: false, elapsed: 60, distance: 0))
        #expect(shouldLookup(inBackground: false, hasLiveActivity: false, elapsed: 0, distance: 75))
    }

    private func shouldLookup(
        inBackground: Bool,
        hasLiveActivity: Bool,
        elapsed: TimeInterval?,
        distance: Double
    ) -> Bool {
        LocationService.ReverseGeocodePolicy.shouldLookup(
            inBackground: inBackground,
            hasRunningLiveActivity: hasLiveActivity,
            elapsed: elapsed,
            distance: distance
        )
    }
}
