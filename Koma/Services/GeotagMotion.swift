import CoreLocation
import CoreMotion
import Foundation

struct GeotagMotionActivity: Equatable {
    enum Kind: Equatable {
        case stationary
        case walking
        case fast
    }

    let kind: Kind
    let startedAt: Date
}

@MainActor
protocol GeotagMotionSource: AnyObject {
    /// Nil when activity classification is unavailable on this device.
    var authorization: CMAuthorizationStatus? { get }
    func observe(_ handler: @escaping (GeotagMotionActivity?) -> Void)
    func stop()
}

@MainActor
final class SystemGeotagMotionSource: GeotagMotionSource {
    private let manager = CMMotionActivityManager()

    var authorization: CMAuthorizationStatus? {
        guard CMMotionActivityManager.isActivityAvailable() else { return nil }
        return CMMotionActivityManager.authorizationStatus()
    }

    func observe(_ handler: @escaping (GeotagMotionActivity?) -> Void) {
        // Starting again replaces the handler and delivers a current-activity snapshot.
        manager.startActivityUpdates(to: .main) { activity in
            MainActor.assumeIsolated {
                handler(activity.flatMap(Self.classify))
            }
        }
    }

    func stop() {
        manager.stopActivityUpdates()
    }

    private static func classify(_ activity: CMMotionActivity) -> GeotagMotionActivity? {
        let flags = [activity.stationary, activity.walking, activity.running, activity.cycling, activity.automotive]
        guard !activity.unknown, flags.filter({ $0 }).count == 1, activity.confidence != .low else { return nil }
        if activity.stationary {
            guard activity.confidence == .high else { return nil }
            return GeotagMotionActivity(kind: .stationary, startedAt: activity.startDate)
        }
        return GeotagMotionActivity(kind: activity.walking ? .walking : .fast, startedAt: activity.startDate)
    }
}

struct GeotagFixSchedule {
    static let observationLifetime: TimeInterval = 20
    static let observationRefreshInterval: TimeInterval = 8
    // Allow the longest rest plus the next request and acquisition latency.
    private static let maximumStableSampleGap: TimeInterval = 205

    private var observation: (activity: GeotagMotionActivity, observedAt: Date)?
    private var stationarySince: Date?
    private var stableAnchor: CLLocation?
    private var lastStableSampleAt: Date?
    private var stableSampleCount = 0

    private(set) var earliestFixDate: Date?

    mutating func requireFreshFix(at date: Date) {
        earliestFixDate = max(earliestFixDate ?? date, date)
    }

    mutating func update(
        activity: GeotagMotionActivity?,
        observedAt: Date,
        isCurrentSnapshot: Bool
    ) {
        guard let activity, activity.startedAt <= observedAt else {
            loseMotionEvidence()
            return
        }

        let previous = observation?.activity
        let sameActivity = previous == activity
        let activityAge = observedAt.timeIntervalSince(activity.startedAt)
        let previousWasStationary = previous?.kind == .stationary
        if !sameActivity, activity.kind != .stationary || previousWasStationary {
            requireFreshFix(at: observedAt)
        }

        guard isCurrentSnapshot || activityAge < Self.observationLifetime else {
            loseMotionEvidence()
            return
        }

        if !sameActivity || !hasCurrentObservation(at: observedAt) {
            resetStableSamples()
            stationarySince = activity.kind == .stationary ? observedAt : nil
        }
        observation = (activity, observedAt)
    }

    mutating func loseMotionEvidence() {
        observation = nil
        stationarySince = nil
        resetStableSamples()
    }

    mutating func discardStableSamples() {
        resetStableSamples()
    }

    func hasCurrentObservation(at date: Date) -> Bool {
        guard let observation else { return false }
        let age = date.timeIntervalSince(observation.observedAt)
        return age >= 0 && age < Self.observationLifetime
    }

    func accepts(_ fix: CLLocation) -> Bool {
        earliestFixDate.map { fix.timestamp >= $0 } ?? true
    }

    func maximumCacheAge(_ phaseOneAge: TimeInterval, at date: Date) -> TimeInterval {
        guard hasCurrentObservation(at: date) else { return phaseOneAge }
        switch observation?.activity.kind {
        case .walking: return min(phaseOneAge, 20)
        case .fast: return min(phaseOneAge, 10)
        case .stationary, nil: return phaseOneAge
        }
    }

    mutating func record(_ fix: CLLocation, at date: Date) {
        guard hasCurrentObservation(at: date), let stationarySince,
              fix.timestamp >= stationarySince, (0...25).contains(fix.horizontalAccuracy),
              fix.speed <= 1 else {
            resetStableSamples()
            return
        }

        if let anchor = stableAnchor, let lastStableSampleAt,
           fix.distance(from: anchor) <= 15,
           fix.timestamp.timeIntervalSince(lastStableSampleAt) <= Self.maximumStableSampleGap {
            if fix.timestamp.timeIntervalSince(lastStableSampleAt) >= 10 {
                self.lastStableSampleAt = fix.timestamp
                stableSampleCount = min(3, stableSampleCount + 1)
            }
        } else {
            stableAnchor = fix
            lastStableSampleAt = fix.timestamp
            stableSampleCount = 1
        }
    }

    func stationaryInterval(at date: Date) -> TimeInterval? {
        guard hasCurrentObservation(at: date), let stationarySince, let stableAnchor,
              let lastStableSampleAt, date.timeIntervalSince(lastStableSampleAt) <= Self.maximumStableSampleGap,
              stableSampleCount >= 3 else { return nil }

        let stableDuration = date.timeIntervalSince(max(stationarySince, stableAnchor.timestamp))
        switch stableDuration {
        case 900...: return 180
        case 300...: return 120
        case 90...: return 60
        default: return nil
        }
    }

    private mutating func resetStableSamples() {
        stableAnchor = nil
        lastStableSampleAt = nil
        stableSampleCount = 0
    }
}
