import CoreLocation
import CoreMotion
import Foundation
import Testing
@testable import Koma

@MainActor
struct GeotagFixScheduleTests {
    private static let epoch = Date(timeIntervalSince1970: 1_760_000_000)

    @Test func stationaryTiersRequireContinuedObservationsAndStableFixes() {
        var schedule = GeotagFixSchedule()
        let activity = GeotagMotionActivity(kind: .stationary, startedAt: Self.epoch.addingTimeInterval(-500))
        for elapsed in 0...900 {
            let date = Self.epoch.addingTimeInterval(TimeInterval(elapsed))
            if elapsed.isMultiple(of: 10) {
                schedule.update(activity: activity, observedAt: date, isCurrentSnapshot: true)
                schedule.record(Self.fix(at: date), at: date)
            }
            switch elapsed {
            case 89: #expect(schedule.stationaryInterval(at: date) == nil)
            case 90: #expect(schedule.stationaryInterval(at: date) == 60)
            case 299: #expect(schedule.stationaryInterval(at: date) == 60)
            case 300: #expect(schedule.stationaryInterval(at: date) == 120)
            case 899: #expect(schedule.stationaryInterval(at: date) == 120)
            case 900: #expect(schedule.stationaryInterval(at: date) == 180)
            default: break
            }
        }
        #expect(schedule.stationaryInterval(at: Self.epoch.addingTimeInterval(920)) == nil)

        let current = Self.epoch.addingTimeInterval(921)
        schedule.update(activity: activity, observedAt: current, isCurrentSnapshot: true)
        schedule.record(Self.fix(at: current), at: current)
        #expect(schedule.stationaryInterval(at: current) == nil)
    }

    @Test func longestRestSurvivesRequestAndAcquisitionLatency() {
        var schedule = GeotagFixSchedule()
        let activity = GeotagMotionActivity(kind: .stationary, startedAt: Self.epoch)
        for elapsed in stride(from: 0, through: 1090, by: 10) {
            let date = Self.epoch.addingTimeInterval(TimeInterval(elapsed))
            schedule.update(activity: activity, observedAt: date, isCurrentSnapshot: true)
            if elapsed <= 900 { schedule.record(Self.fix(at: date), at: date) }
        }
        let nextFix = Self.epoch.addingTimeInterval(1091)
        schedule.record(Self.fix(at: nextFix), at: nextFix)
        #expect(schedule.stationaryInterval(at: nextFix) == 180)
    }

    @Test func stationaryRequiresMultipleGoodFixesAndRejectsDisplacement() {
        for weakFix in [
            Self.fix(at: Self.epoch.addingTimeInterval(100), accuracy: 40),
            Self.fix(at: Self.epoch.addingTimeInterval(100), latitude: 31.21),
            Self.fix(at: Self.epoch.addingTimeInterval(100), speed: 2)
        ] {
            var schedule = GeotagFixSchedule()
            let activity = GeotagMotionActivity(kind: .stationary, startedAt: Self.epoch)
            for elapsed in stride(from: 0, through: 100, by: 10) {
                let date = Self.epoch.addingTimeInterval(TimeInterval(elapsed))
                schedule.update(activity: activity, observedAt: date, isCurrentSnapshot: true)
                if elapsed == 0 || elapsed == 70 {
                    schedule.record(Self.fix(at: date), at: date)
                }
                if elapsed == 90 {
                    #expect(schedule.stationaryInterval(at: date) == nil)
                    schedule.record(Self.fix(at: date), at: date)
                    #expect(schedule.stationaryInterval(at: date) == 60)
                }
            }
            schedule.record(weakFix, at: weakFix.timestamp)
            #expect(schedule.stationaryInterval(at: weakFix.timestamp) == nil)
        }
    }

    @Test func changeCallbacksDoNotTreatDelayedEventsAsCurrentSnapshots() {
        var schedule = GeotagFixSchedule()
        let current = Self.epoch.addingTimeInterval(40)
        let walking = GeotagMotionActivity(kind: .walking, startedAt: Self.epoch)
        schedule.update(activity: walking, observedAt: current, isCurrentSnapshot: false)
        #expect(schedule.maximumCacheAge(25, at: current) == 25)
        #expect(!schedule.accepts(Self.fix(at: Self.epoch)))
        schedule.update(activity: walking, observedAt: current, isCurrentSnapshot: true)
        #expect(schedule.maximumCacheAge(25, at: current) == 20)
        schedule.update(activity: .init(kind: .fast, startedAt: current), observedAt: current, isCurrentSnapshot: false)
        #expect(schedule.maximumCacheAge(25, at: current) == 10)
        schedule.update(activity: nil, observedAt: current, isCurrentSnapshot: false)
        #expect(schedule.maximumCacheAge(25, at: current) == 25)
    }

    @Test func backgroundRestUsesBLERequestsAndMovementRequiresANewFix() {
        var time = Self.epoch
        let source = TestMotionSource()
        source.activity = .init(kind: .stationary, startedAt: time)
        let service = LocationService(
            isInBackground: { false },
            now: { time },
            initialAuthorization: .authorizedAlways,
            motionSource: source,
            isApplicationActive: { true }
        )
        defer { service.stop() }
        service.hasAcknowledgedStationaryFix = { _ in true }
        var delivered: [CLLocation] = []
        service.onLocation = { delivered.append($0) }
        service.start()
        for elapsed in stride(from: 0, through: 90, by: 10) {
            time = Self.epoch.addingTimeInterval(TimeInterval(elapsed))
            service.handleLocationUpdate(Self.fix(at: time))
        }
        service.handleDidEnterBackground()
        #expect(service.stationaryUntil == Self.epoch.addingTimeInterval(150))

        for elapsed in [100.0, 110, 120, 130, 140] {
            time = Self.epoch.addingTimeInterval(elapsed)
            #expect(service.requestFixForCamera() == (elapsed < 115))
            #expect(!service.isUpdating)
        }
        #expect(service.cameraLocation == nil)
        #expect(delivered.count == 10)

        // A BLE request at the planned wake starts one acquisition and the new fix can renew rest.
        time = Self.epoch.addingTimeInterval(150)
        #expect(!service.requestFixForCamera())
        #expect(service.isAwaitingBackgroundFix)
        service.handleLocationUpdate(Self.fix(at: time))
        #expect(service.stationaryUntil == Self.epoch.addingTimeInterval(210))

        // Walking breaks rest immediately, even though the previous fix is still young.
        time = Self.epoch.addingTimeInterval(155)
        source.emit(.init(kind: .walking, startedAt: time))
        #expect(service.stationaryUntil == nil)
        #expect(service.cameraLocation == nil)
        #expect(!service.isUpdating)
        #expect(!service.requestFixForCamera())
        #expect(service.isAwaitingBackgroundFix)
        service.handleLocationUpdate(Self.fix(at: time.addingTimeInterval(-1)))
        #expect(service.isAwaitingBackgroundFix)
        service.handleLocationUpdate(Self.fix(at: time))
        #expect(!service.isAwaitingBackgroundFix)
        #expect(service.cameraLocation?.timestamp == time)

        // Faster travel needs a fix less than ten seconds old, including at acquisition.
        time = Self.epoch.addingTimeInterval(156)
        source.emit(.init(kind: .fast, startedAt: time))
        #expect(!service.requestFixForCamera())
        time = Self.epoch.addingTimeInterval(168)
        service.handleLocationUpdate(Self.fix(at: time.addingTimeInterval(-10)))
        #expect(service.isAwaitingBackgroundFix)
        service.handleLocationUpdate(Self.fix(at: time))
        #expect(service.cameraLocation?.timestamp == time)
        #expect(!service.isAwaitingBackgroundFix)
    }

    @Test func unansweredMotionRefreshFallsBackOnTheNextBLERequest() {
        var time = Self.epoch
        let source = TestMotionSource()
        source.activity = .init(kind: .stationary, startedAt: time)
        let service = LocationService(
            isInBackground: { false }, now: { time }, initialAuthorization: .authorizedAlways,
            motionSource: source, isApplicationActive: { true }
        )
        defer { service.stop() }
        service.hasAcknowledgedStationaryFix = { _ in true }
        service.start()
        for elapsed in stride(from: 0, through: 90, by: 10) {
            time = Self.epoch.addingTimeInterval(TimeInterval(elapsed))
            service.handleLocationUpdate(Self.fix(at: time))
        }
        service.handleDidEnterBackground()
        #expect(service.stationaryUntil != nil)
        source.deliversSnapshot = false
        time = Self.epoch.addingTimeInterval(115)
        #expect(!service.isUpdating)
        #expect(!service.requestFixForCamera())
        #expect(service.stationaryUntil == nil)
        #expect(service.isAwaitingBackgroundFix)
    }

    @Test func stationaryRestRequiresCameraAcknowledgementOnceCacheExpires() {
        var time = Self.epoch
        let source = TestMotionSource()
        source.activity = .init(kind: .stationary, startedAt: time)
        let service = LocationService(
            isInBackground: { false }, now: { time }, initialAuthorization: .authorizedAlways,
            motionSource: source, isApplicationActive: { true }
        )
        defer { service.stop() }
        service.start()
        for elapsed in stride(from: 0, through: 90, by: 10) {
            time = Self.epoch.addingTimeInterval(TimeInterval(elapsed))
            service.handleLocationUpdate(Self.fix(at: time))
        }
        service.handleDidEnterBackground()
        #expect(service.stationaryUntil == Self.epoch.addingTimeInterval(150))
        for elapsed in [100.0, 110] {
            time = Self.epoch.addingTimeInterval(elapsed)
            #expect(service.requestFixForCamera())
        }
        time = Self.epoch.addingTimeInterval(115)
        #expect(!service.requestFixForCamera())
        #expect(service.stationaryUntil == nil)
        #expect(service.isAwaitingBackgroundFix)
    }

    @Test func motionPermissionRequiresActiveForegroundAuthorizedCameraSession() {
        let source = TestMotionSource()
        source.authorization = .notDetermined
        let service = LocationService(
            isInBackground: { false }, initialAuthorization: .notDetermined,
            motionSource: source, isApplicationActive: { source.isApplicationActive }
        )
        service.start()
        service.handleAuthorizationChange(.authorizedAlways)
        #expect(source.observations == 0)
        service.handleDidEnterBackground()
        #expect(!service.requestFixForCamera())
        #expect(source.observations == 0)
        service.handleWillEnterForeground()
        source.isApplicationActive = true
        service.handleDidBecomeActive()
        #expect(source.observations == 1)
        service.stop()
        #expect(source.stops == 1)
    }

    @Test(arguments: [CMAuthorizationStatus.denied, nil])
    func deniedOrUnavailableMotionPreservesStandardCameraRequests(_ motionAuthorization: CMAuthorizationStatus?) {
        var time = Self.epoch
        let source = TestMotionSource()
        source.authorization = motionAuthorization
        let service = LocationService(
            isInBackground: { false }, now: { time }, initialAuthorization: .authorizedAlways,
            motionSource: source, isApplicationActive: { true }
        )
        defer { service.stop() }
        service.start()
        service.handleLocationUpdate(Self.fix(at: time))
        service.handleDidEnterBackground()
        time = Self.epoch.addingTimeInterval(24)
        #expect(service.requestFixForCamera())
        #expect(!service.isUpdating)
        time = Self.epoch.addingTimeInterval(25)
        #expect(!service.requestFixForCamera())
        #expect(service.isAwaitingBackgroundFix)
        #expect(service.stationaryUntil == nil)
        #expect(source.observations == 0)
    }

    private static func fix(
        at date: Date,
        accuracy: CLLocationAccuracy = 8,
        latitude: Double = 31.2,
        speed: CLLocationSpeed = 0
    ) -> CLLocation {
        CLLocation(
            coordinate: .init(latitude: latitude, longitude: 121.45),
            altitude: 12,
            horizontalAccuracy: accuracy,
            verticalAccuracy: 5,
            course: -1,
            speed: speed,
            timestamp: date
        )
    }
}

@MainActor
private final class TestMotionSource: GeotagMotionSource {
    var authorization: CMAuthorizationStatus? = .authorized
    var isApplicationActive = false
    var activity: GeotagMotionActivity?
    var deliversSnapshot = true
    private(set) var observations = 0
    private(set) var stops = 0
    private var handler: ((GeotagMotionActivity?) -> Void)?

    func observe(_ handler: @escaping (GeotagMotionActivity?) -> Void) {
        self.handler = handler
        observations += 1
        if deliversSnapshot { handler(activity) }
    }

    func stop() {
        handler = nil
        stops += 1
    }

    func emit(_ activity: GeotagMotionActivity?) {
        self.activity = activity
        handler?(activity)
    }
}
