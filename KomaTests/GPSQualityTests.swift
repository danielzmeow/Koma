import Foundation
import Testing
@testable import Koma

struct GPSQualityTests {
    private let measuredAt = Date(timeIntervalSince1970: 1_000)

    @Test func acknowledgedFixCanAlreadyBeStale() {
        let acknowledgedAt = measuredAt.addingTimeInterval(20)
        let quality = GPSQuality(
            sync: acknowledgedAt,
            fix: measuredAt,
            accuracy: 5,
            stationaryUntil: nil,
            now: measuredAt.addingTimeInterval(60)
        )
        #expect(quality == .stale)
    }

    @Test func plannedRestRemainsStationaryThroughAcquisitionGrace() {
        let deadline = measuredAt.addingTimeInterval(120)
        let state = GeotagActivityAttributes.ContentState(
            status: .ready,
            horizontalAccuracy: 5,
            lastSync: measuredAt.addingTimeInterval(1),
            fixTimestamp: measuredAt,
            stationaryUntil: deadline
        )

        let expiry = deadline.addingTimeInterval(GPSQuality.stationaryGrace)
        #expect(state.gpsStaleDate == expiry)
        #expect(state.gpsQuality(at: expiry.addingTimeInterval(-1)) == .stationary)
        #expect(state.gpsQuality(at: expiry) == .stale)
    }

    @Test func repeatedRestNeedsAnotherAcknowledgedFixToExtendDeadline() {
        var window = AcknowledgedStationaryWindow()
        let firstDeadline = measuredAt.addingTimeInterval(120)
        let secondFix = firstDeadline.addingTimeInterval(1)
        let secondDeadline = secondFix.addingTimeInterval(120)

        window.update(plannedUntil: firstDeadline, supportingFixAt: measuredAt, acknowledgedFixAt: nil)
        #expect(window.deadline == nil)
        window.update(plannedUntil: firstDeadline, supportingFixAt: measuredAt, acknowledgedFixAt: measuredAt)
        #expect(window.deadline == firstDeadline)
        window.update(plannedUntil: secondDeadline, supportingFixAt: secondFix, acknowledgedFixAt: measuredAt)
        #expect(window.deadline == firstDeadline)
        window.update(plannedUntil: secondDeadline, supportingFixAt: secondFix, acknowledgedFixAt: secondFix)
        #expect(window.deadline == secondDeadline)
        window.update(plannedUntil: nil, supportingFixAt: nil, acknowledgedFixAt: secondFix)
        #expect(window.deadline == nil)
    }

    @Test func oldLiveActivityStateDecodesWithExistingFreshness() throws {
        let data = Data("""
        {"cameraName":"Camera","modelTitle":"X-E5","status":"ready","horizontalAccuracy":10,"lastSync":1000,"syncCount":1}
        """.utf8)
        let state = try JSONDecoder().decode(GeotagActivityAttributes.ContentState.self, from: data)
        #expect(state.fixTimestamp == nil)
        #expect(state.stationaryUntil == nil)
        #expect(state.gpsStaleDate == state.lastSync?.addingTimeInterval(GPSQuality.freshnessLimit))
    }
}
