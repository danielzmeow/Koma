//
//  LocationService.swift
//  Koma
//
//  CoreLocation wrapper providing a fresh WGS-84 fix in the foreground and
//  background. Targets iOS 16; opportunistically uses the iOS 17+ background
//  session APIs when available.
//

import Combine
import CoreLocation
import CoreMotion
import Foundation
import UIKit

@MainActor
final class LocationService: NSObject, ObservableObject, CLLocationManagerDelegate {
    struct BackgroundPolicy: Equatable {
        let allowsBackgroundUpdates: Bool
        let showsBackgroundIndicator: Bool
        let keepBackgroundActivitySession: Bool
        let createBackgroundActivitySession: Bool

        /// `Always` uses `allowsBackgroundLocationUpdates` directly without a blue pill,
        /// enabled only while actively acquiring/streaming fixes so the GPS radio and
        /// status-bar indicator turn off between background camera requests.
        /// `WhenInUse` requires a foreground-created `CLBackgroundActivitySession` to
        /// remain alive while the camera is armed; invalidating it during background sleep
        /// prevents iOS from delivering fixes on subsequent background camera wakes.
        static func resolve(
            authorization: CLAuthorizationStatus,
            isArmed: Bool,
            isUpdating: Bool,
            inBackground: Bool
        ) -> BackgroundPolicy {
            guard isArmed else {
                return BackgroundPolicy(
                    allowsBackgroundUpdates: false,
                    showsBackgroundIndicator: false,
                    keepBackgroundActivitySession: false,
                    createBackgroundActivitySession: false
                )
            }
            switch authorization {
            case .authorizedAlways:
                return BackgroundPolicy(
                    allowsBackgroundUpdates: isUpdating,
                    showsBackgroundIndicator: false,
                    keepBackgroundActivitySession: false,
                    createBackgroundActivitySession: false
                )
            case .authorizedWhenInUse:
                return BackgroundPolicy(
                    allowsBackgroundUpdates: isUpdating,
                    showsBackgroundIndicator: false,
                    keepBackgroundActivitySession: true,
                    createBackgroundActivitySession: !inBackground
                )
            default:
                return BackgroundPolicy(
                    allowsBackgroundUpdates: false,
                    showsBackgroundIndicator: false,
                    keepBackgroundActivitySession: false,
                    createBackgroundActivitySession: false
                )
            }
        }
    }

    /// Most recent location fix (WGS-84, as delivered by CoreLocation).
    @Published private(set) var location: CLLocation?
    @Published private(set) var authorization: CLAuthorizationStatus
    /// Human-readable place name for the current fix (reverse-geocoded).
    @Published private(set) var placeName: String?
    /// Next GPS acquisition planned for a stationary background session.
    @Published private(set) var stationaryUntil: Date?
    private(set) var stationaryFixDate: Date?

    /// True while a geotag-capable camera session is active (even if GPS is sleeping between requests).
    private(set) var isArmed = false
    /// True while `CLLocationManager` is actively streaming updates.
    private(set) var isUpdating = false
    /// True while acquiring a single on-demand fix in the background.
    var isAwaitingBackgroundFix: Bool { backgroundAcquisitionStartedAt != nil }

    private(set) var backgroundAcquisitionCount = 0
    private(set) var backgroundAcquisitionActiveDuration: TimeInterval = 0
    private(set) var backgroundCacheHits = 0
    private(set) var backgroundCameraRequests = 0

    private let manager = CLLocationManager()
    private let cacheFreshness: TimeInterval
    private let targetAccuracy: CLLocationAccuracy
    private let maximumBackgroundAccuracy: CLLocationAccuracy = 150
    private let refinementGrace: Duration
    private let acquisitionTimeout: Duration
    private let routineAcquisitionTimeout: Duration
    private let isInBackground: @MainActor () -> Bool
    private let now: () -> Date
    private let sleep: @MainActor (Duration) async throws -> Void
    private let motionSource: (any GeotagMotionSource)?
    private let isApplicationActive: @MainActor () -> Bool
    private var fixSchedule = GeotagFixSchedule()
    private var motionObservationID: UUID?
    private var motionObservationRequestedAt: Date?
    private var appInBackground: Bool
    private var backgroundSession: Any?
    private var anchor: CLLocation?
    private var refresh: Task<Void, Never>?
    private var bestCandidateFix: CLLocation?
    private var backgroundAcquisitionStartedAt: Date?
    private var backgroundRetryDelay: TimeInterval = 0
    private var nextBackgroundAcquisitionAt: Date?
    private var backgroundDiagnosticsChanged = false
    private var acquisitionTimeoutTask: Task<Void, Never>?
    private var refinementTask: Task<Void, Never>?
    private var lifecycleCancellables: Set<AnyCancellable> = []

    private var isAuthorizedForLocation: Bool {
        authorization == .authorizedAlways || authorization == .authorizedWhenInUse
    }

    // Limit stationary callbacks in the foreground while keeping fixes fresh.
    private func adapt(to fix: CLLocation) {
        guard isUpdating, !isAwaitingBackgroundFix else { return }
        if fix.horizontalAccuracy > 30 || fix.speed > 1 || anchor.map({ fix.distance(from: $0) > 15 }) != false {
            anchor = fix
            manager.distanceFilter = kCLDistanceFilterNone
            refresh?.cancel()
            refresh = nil
        } else if let anchor, fix.timestamp.timeIntervalSince(anchor.timestamp) >= 90, refresh == nil {
            manager.distanceFilter = 10
            refresh = Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let self, self.isUpdating, !self.isAwaitingBackgroundFix else { return }
                self.manager.distanceFilter = kCLDistanceFilterNone
                self.refresh = nil
            }
        }
    }

    struct ReverseGeocodePolicy {
        static let backgroundMinimumDistance: CLLocationDistance = 300

        static func shouldLookup(
            inBackground: Bool,
            hasRunningLiveActivity: Bool,
            elapsed: TimeInterval?,
            distance: CLLocationDistance
        ) -> Bool {
            if inBackground {
                guard hasRunningLiveActivity else { return false }
                guard let elapsed else { return true }
                return elapsed >= 120 && distance >= backgroundMinimumDistance
            }
            guard let elapsed else { return true }
            return elapsed >= 60 || distance >= 75
        }
    }

    private let geocoder = CLGeocoder()
    private var lastGeocode: (location: CLLocation, date: Date)?
    private var namedLocation: CLLocation?
    private var geocodeRequestID: UUID?
    var hasRunningLiveActivity: () -> Bool = { false }
    var hasAcknowledgedStationaryFix: (Date) -> Bool = { _ in false }

    /// Called on every fresh fix (main actor).
    var onLocation: ((CLLocation) -> Void)?
    /// Log sink (line-oriented), main actor.
    var onLog: ((String) -> Void)?

    init(
        cacheFreshness: TimeInterval = 25,
        targetAccuracy: CLLocationAccuracy = 65,
        refinementGrace: Duration = .seconds(2),
        acquisitionTimeout: Duration = .seconds(10),
        routineAcquisitionTimeout: Duration = .seconds(5),
        isInBackground: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .background },
        now: @escaping () -> Date = { Date() },
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        initialAuthorization: CLAuthorizationStatus? = nil,
        motionSource: (any GeotagMotionSource)? = nil,
        isApplicationActive: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
    ) {
        self.cacheFreshness = cacheFreshness
        self.targetAccuracy = targetAccuracy
        self.refinementGrace = refinementGrace
        self.acquisitionTimeout = acquisitionTimeout
        self.routineAcquisitionTimeout = routineAcquisitionTimeout
        self.isInBackground = isInBackground
        self.now = now
        self.sleep = sleep
        self.motionSource = motionSource ?? (initialAuthorization == nil ? SystemGeotagMotionSource() : nil)
        self.isApplicationActive = isApplicationActive
        self.appInBackground = isInBackground()
        authorization = initialAuthorization ?? manager.authorizationStatus
        super.init()
        if initialAuthorization == nil {
            manager.delegate = self
        }
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .other
        manager.showsBackgroundLocationIndicator = false

        NotificationCenter.default
            .publisher(for: UIApplication.willEnterForegroundNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleWillEnterForeground()
            }
            .store(in: &lifecycleCancellables)

        NotificationCenter.default
            .publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleDidBecomeActive()
            }
            .store(in: &lifecycleCancellables)

        NotificationCenter.default
            .publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleDidEnterBackground()
            }
            .store(in: &lifecycleCancellables)
    }

    func requestAuthorization() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse:
            manager.requestAlwaysAuthorization()
        default:
            break
        }
    }

    /// True when the last delivered fix is still fresh and accurate enough to
    /// answer a background camera request without waking the GPS radio.
    func hasFreshCachedFix(at referenceDate: Date? = nil) -> Bool {
        guard let location, fixSchedule.accepts(location) else { return false }
        return isUsableCameraCache(location, at: referenceDate ?? now())
            && location.horizontalAccuracy <= targetAccuracy
    }

    var cameraLocation: CLLocation? {
        guard let location, fixSchedule.accepts(location) else { return nil }
        let current = now()
        if appInBackground {
            return isUsableCameraCache(location, at: current) ? location : nil
        }
        guard location.horizontalAccuracy >= 0,
              abs(location.timestamp.timeIntervalSince(current)) < 30 else { return nil }
        return location
    }

    private func isUsableBackgroundFix(_ fix: CLLocation, at date: Date) -> Bool {
        fix.horizontalAccuracy >= 0
            && fix.horizontalAccuracy <= maximumBackgroundAccuracy
            && abs(fix.timestamp.timeIntervalSince(date)) < cacheFreshness
    }

    private func isUsableCameraCache(_ fix: CLLocation, at date: Date) -> Bool {
        isUsableBackgroundFix(fix, at: date)
            && abs(fix.timestamp.timeIntervalSince(date)) < fixSchedule.maximumCacheAge(cacheFreshness, at: date)
    }

    /// Arm location delivery for an active geotag-capable camera connection.
    /// In the foreground, GPS streams live updates. In the background, GPS stays
    /// off except for short one-shot acquisitions when the camera needs a fresh fix.
    /// We deliberately do **not** use significant-location-change monitoring so
    /// force-quitting never relaunches the app due to movement.
    func start() {
        guard !isArmed else { return }
        isArmed = true
        let current = now()
        if motionSource?.authorization == .authorized {
            fixSchedule.requireFreshFix(at: current)
        }
        refreshMotionIfNeeded(at: current)
        if appInBackground {
            if hasFreshCachedFix() {
                syncBackgroundLocationPolicy()
            } else {
                beginBackgroundAcquisition(reason: nil)
            }
        } else {
            beginForegroundUpdates(reason: nil)
        }
    }

    /// Satisfy an explicit camera `locationRequest`. Returns `true` if a fresh
    /// cached fix is already ready to send immediately without waking GPS;
    /// returns `false` while waiting for a fix or during a background cooldown.
    @discardableResult
    func requestFixForCamera() -> Bool {
        guard isArmed else { return false }
        let current = now()
        refreshMotionIfNeeded(at: current)
        if !appInBackground {
            beginForegroundUpdates(reason: nil)
            return cameraLocation != nil
        }
        backgroundCameraRequests += 1
        backgroundDiagnosticsChanged = true
        if !fixSchedule.hasCurrentObservation(at: current) {
            setStationaryRest(nil, fixDate: nil)
        }
        let cacheHit = hasFreshCachedFix(at: current)
        if cacheHit {
            backgroundCacheHits += 1
        } else {
            let isBeforeScheduledWake = stationaryUntil.map { current < $0 } ?? false
            let canRest = isBeforeScheduledWake && stationaryFixDate.map(hasAcknowledgedStationaryFix) == true
            if !canRest {
                if isBeforeScheduledWake { setStationaryRest(nil, fixDate: nil) }
                beginBackgroundAcquisition(reason: "camera request")
            }
        }
        if backgroundCameraRequests.isMultiple(of: 20) {
            logBackgroundDiagnostics()
        }
        return cacheHit
    }

    func stop() {
        cancelReverseGeocode()
        isArmed = false
        stopMotionObservation()
        fixSchedule = GeotagFixSchedule()
        let current = now()
        if isAwaitingBackgroundFix {
            // Reconnects should not immediately restart an interrupted acquisition.
            let debounceUntil = current.addingTimeInterval(10)
            nextBackgroundAcquisitionAt = max(nextBackgroundAcquisitionAt ?? debounceUntil, debounceUntil)
        }
        endBackgroundAcquisition(at: current)
        sleepUpdates(reason: nil)
        logBackgroundDiagnostics()
    }

    func handleWillEnterForeground() {
        appInBackground = false
        setStationaryRest(nil, fixDate: nil)
        if isArmed {
            beginForegroundUpdates(reason: "foreground")
        } else {
            syncBackgroundLocationPolicy()
        }
    }

    func handleDidBecomeActive() {
        appInBackground = false
        if isArmed {
            refreshMotionIfNeeded(at: now())
            beginForegroundUpdates(reason: "foreground")
        } else {
            syncBackgroundLocationPolicy()
        }
    }

    func handleDidEnterBackground() {
        appInBackground = true
        if !hasRunningLiveActivity() {
            cancelReverseGeocode()
        }
        guard isArmed else {
            syncBackgroundLocationPolicy()
            return
        }
        let current = now()
        refreshMotionIfNeeded(at: current)
        if isAwaitingBackgroundFix {
            syncBackgroundLocationPolicy()
        } else if hasFreshCachedFix(at: current) {
            updateStationaryRest(from: location, at: current)
            sleepUpdates(reason: "background idle")
        } else if isUpdating {
            beginBackgroundAcquisition(reason: nil)
        } else {
            syncBackgroundLocationPolicy()
        }
    }

    private func beginForegroundUpdates(reason: String?) {
        guard isArmed else { return }
        endBackgroundAcquisition(at: now())
        let wasSleeping = !isUpdating
        beginLocationUpdatesIfNeeded(accuracy: kCLLocationAccuracyBest)
        if wasSleeping, isUpdating, let reason {
            onLog?("GPS resumed (\(reason)).")
        }
    }

    private func beginBackgroundAcquisition(reason: String?) {
        guard isArmed, !isAwaitingBackgroundFix else { return }
        guard isAuthorizedForLocation else {
            syncBackgroundLocationPolicy()
            return
        }
        let current = now()
        if let nextBackgroundAcquisitionAt, current < nextBackgroundAcquisitionAt {
            if isUpdating {
                sleepUpdates(reason: "background cooldown")
            } else {
                syncBackgroundLocationPolicy()
            }
            return
        }

        let isColdStart = backgroundAcquisitionCount == 0 && location == nil
        let timeout = isColdStart ? acquisitionTimeout : routineAcquisitionTimeout
        backgroundAcquisitionCount += 1
        backgroundAcquisitionStartedAt = current
        let wasSleeping = !isUpdating
        beginLocationUpdatesIfNeeded(accuracy: kCLLocationAccuracyNearestTenMeters)
        if wasSleeping, isUpdating, let reason {
            onLog?("GPS resumed (\(reason)).")
        }
        acquisitionTimeoutTask = Task { [weak self, sleep] in
            do {
                try await sleep(timeout)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.isAwaitingBackgroundFix else { return }
            self.finishBackgroundAcquisition(with: self.bestCandidateFix)
        }
    }

    private func beginLocationUpdatesIfNeeded(accuracy: CLLocationAccuracy) {
        guard isAuthorizedForLocation else {
            syncBackgroundLocationPolicy()
            return
        }
        manager.desiredAccuracy = accuracy
        if isAwaitingBackgroundFix {
            refresh?.cancel()
            refresh = nil
            manager.distanceFilter = kCLDistanceFilterNone
        }
        guard !isUpdating else {
            syncBackgroundLocationPolicy()
            return
        }
        isUpdating = true
        syncBackgroundLocationPolicy()
        manager.startUpdatingLocation()
    }

    private func sleepUpdates(reason: String?) {
        let wasUpdating = isUpdating
        isUpdating = false
        refresh?.cancel()
        refresh = nil
        anchor = nil
        manager.distanceFilter = kCLDistanceFilterNone
        manager.stopUpdatingLocation()
        syncBackgroundLocationPolicy()
        if wasUpdating, let reason {
            onLog?("GPS paused (\(reason)).")
        }
    }

    private func finishBackgroundAcquisition(with candidate: CLLocation?) {
        let current = now()
        let fix = candidate.flatMap {
            isUsableCameraCache($0, at: current) && fixSchedule.accepts($0) ? $0 : nil
        }
        if let fix, fix.horizontalAccuracy <= targetAccuracy {
            resetBackgroundCooldown()
        } else {
            increaseBackgroundCooldown(at: current)
        }
        endBackgroundAcquisition(at: current)
        sleepUpdates(reason: fix == nil ? "no fix" : "fix delivered")
        guard let fix else {
            fixSchedule.discardStableSamples()
            setStationaryRest(nil, fixDate: nil)
            return
        }
        fixSchedule.record(fix, at: current)
        updateStationaryRest(from: fix, at: current)
        publishFix(fix)
    }

    private func increaseBackgroundCooldown(at date: Date) {
        backgroundRetryDelay = min(60, max(10, backgroundRetryDelay * 2))
        nextBackgroundAcquisitionAt = date.addingTimeInterval(backgroundRetryDelay)
    }

    private func resetBackgroundCooldown() {
        backgroundRetryDelay = 0
        nextBackgroundAcquisitionAt = nil
    }

    private func logBackgroundDiagnostics() {
        guard backgroundDiagnosticsChanged, let onLog else { return }
        backgroundDiagnosticsChanged = false
        let activeSeconds = backgroundAcquisitionActiveDuration.formatted(.number.precision(.fractionLength(1)))
        let cacheRate = backgroundCameraRequests == 0 ? 0 : Double(backgroundCacheHits) / Double(backgroundCameraRequests)
        let hitPercent = cacheRate.formatted(.percent.precision(.fractionLength(0)))
        onLog("Background GPS • \(backgroundAcquisitionCount) acquisitions • \(activeSeconds)s active • cache \(backgroundCacheHits)/\(backgroundCameraRequests) (\(hitPercent))")
    }

    private func scheduleRefinementFlushIfNeeded() {
        guard refinementTask == nil else { return }
        let grace = refinementGrace
        refinementTask = Task { [weak self, sleep] in
            do {
                try await sleep(grace)
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.isAwaitingBackgroundFix else { return }
            self.finishBackgroundAcquisition(with: self.bestCandidateFix)
        }
    }

    private func endBackgroundAcquisition(at date: Date) {
        guard let startedAt = backgroundAcquisitionStartedAt else { return }
        backgroundAcquisitionStartedAt = nil
        bestCandidateFix = nil
        acquisitionTimeoutTask?.cancel()
        acquisitionTimeoutTask = nil
        refinementTask?.cancel()
        refinementTask = nil
        backgroundAcquisitionActiveDuration += max(0, date.timeIntervalSince(startedAt))
        backgroundDiagnosticsChanged = true
    }

    private func syncBackgroundLocationPolicy() {
        let policy = BackgroundPolicy.resolve(
            authorization: authorization,
            isArmed: isArmed,
            isUpdating: isUpdating,
            inBackground: appInBackground
        )
        manager.allowsBackgroundLocationUpdates = policy.allowsBackgroundUpdates
        manager.showsBackgroundLocationIndicator = policy.showsBackgroundIndicator

        if !policy.keepBackgroundActivitySession {
            invalidateBackgroundSession()
        } else if policy.createBackgroundActivitySession, !isInBackground(), backgroundSession == nil {
            if #available(iOS 17.0, *) {
                backgroundSession = CLBackgroundActivitySession()
            }
        }
    }

    private func invalidateBackgroundSession() {
        if #available(iOS 17.0, *), let session = backgroundSession as? CLBackgroundActivitySession {
            session.invalidate()
        }
        backgroundSession = nil
    }

    // MARK: Motion-assisted background scheduling

    private func refreshMotionIfNeeded(at date: Date) {
        guard isArmed, isAuthorizedForLocation, let motionSource else { return }
        switch motionSource.authorization {
        case .authorized:
            if let requestedAt = motionObservationRequestedAt,
               date.timeIntervalSince(requestedAt) < GeotagFixSchedule.observationRefreshInterval {
                return
            }
        case .notDetermined:
            // Starting activity updates can prompt for permission.
            guard motionObservationID == nil, !appInBackground, !isInBackground(), isApplicationActive() else { return }
        default:
            if motionObservationID != nil { stopMotionObservation() }
            return
        }

        let observationID = UUID()
        motionObservationID = observationID
        motionObservationRequestedAt = date
        var isFirstDelivery = true
        motionSource.observe { [weak self] activity in
            guard let self, self.motionObservationID == observationID else { return }
            let observedAt = self.now()
            // A callback queued across suspension cannot renew the observation by itself.
            let isCurrentSnapshot = isFirstDelivery
                && (0..<GeotagFixSchedule.observationLifetime).contains(observedAt.timeIntervalSince(date))
            isFirstDelivery = false
            self.fixSchedule.update(activity: activity, observedAt: observedAt, isCurrentSnapshot: isCurrentSnapshot)
            if self.fixSchedule.stationaryInterval(at: observedAt) == nil {
                self.setStationaryRest(nil, fixDate: nil)
            }
        }
    }

    private func stopMotionObservation() {
        if motionObservationID != nil { motionSource?.stop() }
        motionObservationID = nil
        motionObservationRequestedAt = nil
        fixSchedule.loseMotionEvidence()
        setStationaryRest(nil, fixDate: nil)
    }

    private func updateStationaryRest(from fix: CLLocation?, at date: Date) {
        guard let fix, let interval = fixSchedule.stationaryInterval(at: date) else {
            setStationaryRest(nil, fixDate: nil)
            return
        }
        let deadline = fix.timestamp.addingTimeInterval(interval)
        setStationaryRest(deadline, fixDate: fix.timestamp)
    }

    private func setStationaryRest(_ deadline: Date?, fixDate: Date?) {
        stationaryFixDate = fixDate
        if stationaryUntil != deadline { stationaryUntil = deadline }
    }

    // MARK: CLLocationManagerDelegate (delivered on the main queue)

    func handleAuthorizationChange(_ status: CLAuthorizationStatus) {
        authorization = status
        if !isAuthorizedForLocation { stopMotionObservation() }
        if status == .denied || status == .restricted {
            location = nil
            placeName = nil
            cancelReverseGeocode()
            lastGeocode = nil
            namedLocation = nil
            endBackgroundAcquisition(at: now())
            sleepUpdates(reason: nil)
            return
        }
        syncBackgroundLocationPolicy()
        guard isArmed, isAuthorizedForLocation else { return }
        refreshMotionIfNeeded(at: now())
        if !appInBackground {
            beginForegroundUpdates(reason: nil)
        } else if isAwaitingBackgroundFix, !isUpdating {
            beginLocationUpdatesIfNeeded(accuracy: kCLLocationAccuracyNearestTenMeters)
        }
    }

    func handleLocationUpdate(_ latest: CLLocation) {
        let current = now()
        guard isUpdating, latest.horizontalAccuracy >= 0,
              abs(latest.timestamp.timeIntervalSince(current)) < 30 else { return }
        if !appInBackground { refreshMotionIfNeeded(at: current) }
        guard fixSchedule.accepts(latest) else { return }

        if isAwaitingBackgroundFix {
            guard isUsableCameraCache(latest, at: current) else { return }
            if let previous = location, latest.timestamp <= previous.timestamp {
                return
            }
            if latest.horizontalAccuracy <= targetAccuracy {
                finishBackgroundAcquisition(with: latest)
            } else {
                if let previous = bestCandidateFix, fixSchedule.accepts(previous),
                   isUsableCameraCache(previous, at: current),
                   previous.horizontalAccuracy < latest.horizontalAccuracy {
                    return
                }
                bestCandidateFix = latest
                scheduleRefinementFlushIfNeeded()
            }
            return
        }

        if latest.horizontalAccuracy <= targetAccuracy {
            resetBackgroundCooldown()
        }
        fixSchedule.record(latest, at: current)
        adapt(to: latest)
        publishFix(latest)
    }

    private func publishFix(_ fix: CLLocation) {
        location = fix
        if let namedLocation,
           fix.distance(from: namedLocation) >= ReverseGeocodePolicy.backgroundMinimumDistance {
            self.namedLocation = nil
            placeName = nil
        }
        onLocation?(fix)
        reverseGeocodeIfNeeded(fix)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated {
            handleAuthorizationChange(status)
        }
    }

    nonisolated func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        MainActor.assumeIsolated {
            handleLocationUpdate(latest)
        }
    }

    // MARK: Reverse geocoding

    private func reverseGeocodeIfNeeded(_ location: CLLocation) {
        guard isArmed, geocodeRequestID == nil else { return }
        let current = now()
        let inBackground = appInBackground || isInBackground()
        guard ReverseGeocodePolicy.shouldLookup(
            inBackground: inBackground,
            hasRunningLiveActivity: inBackground && hasRunningLiveActivity(),
            elapsed: lastGeocode.map { current.timeIntervalSince($0.date) },
            distance: lastGeocode.map { location.distance(from: $0.location) } ?? 0
        ) else { return }

        let requestID = UUID()
        geocodeRequestID = requestID
        lastGeocode = (location, current)
        geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, _ in
            let name = placemarks?.first.map(LocationService.shortAddress(from:))
            Task { @MainActor [weak self] in
                guard let self, self.geocodeRequestID == requestID else { return }
                self.geocodeRequestID = nil
                let inBackground = self.appInBackground || self.isInBackground()
                guard let name, !inBackground || self.hasRunningLiveActivity(),
                      let latest = self.location,
                      latest.distance(from: location) < ReverseGeocodePolicy.backgroundMinimumDistance else { return }
                self.namedLocation = location
                self.placeName = name
            }
        }
    }

    private func cancelReverseGeocode() {
        guard geocodeRequestID != nil else { return }
        geocodeRequestID = nil
        geocoder.cancelGeocode()
    }

    /// Build a compact, fairly specific "Street/POI, District" string from a
    /// placemark — e.g. "Hengshan Rd, Xuhui" rather than just "Xuhui, Shanghai".
    nonisolated private static func shortAddress(from p: CLPlacemark) -> String {
        // Street with number when available, e.g. "Hengshan Rd 880".
        let street: String? = {
            guard let road = p.thoroughfare else { return nil }
            if let no = p.subThoroughfare { return "\(road) \(no)" }
            return road
        }()
        // Most specific line: a named place / street, then the district / city.
        let specific = p.areasOfInterest?.first ?? street ?? p.name
        let area = p.subLocality ?? p.locality ?? p.administrativeArea

        var parts: [String] = []
        for case let c? in [specific, area, p.locality] {
            guard !c.isEmpty else { continue }
            // Skip anything already represented (avoids "Xuhui, Xuhui District").
            if parts.contains(where: { $0.contains(c) || c.contains($0) }) { continue }
            parts.append(c)
        }
        if parts.isEmpty { return p.name ?? String(localized: "Unknown location") }
        return parts.prefix(2).joined(separator: ", ")
    }

    nonisolated func locationManager(_: CLLocationManager, didFailWithError error: Error) {
        let isDenied = (error as? CLError)?.code == .denied
        MainActor.assumeIsolated {
            if isDenied {
                handleAuthorizationChange(.denied)
            }
        }
    }
}

extension LocationService {
    func applyDemoLocation(
        _ location: CLLocation?,
        placeName: String?,
        authorization: CLAuthorizationStatus? = nil
    ) {
        self.location = location
        self.placeName = placeName
        if let authorization {
            self.authorization = authorization
        }
    }
}
