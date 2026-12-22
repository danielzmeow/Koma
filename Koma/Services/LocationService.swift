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

    /// True while a geotag-capable camera session is active (even if GPS is sleeping between requests).
    private(set) var isArmed = false
    /// True while `CLLocationManager` is actively streaming updates.
    private(set) var isUpdating = false
    /// True while acquiring a single on-demand fix in the background.
    private(set) var isAwaitingBackgroundFix = false

    private let manager = CLLocationManager()
    private let cacheFreshness: TimeInterval
    private let targetAccuracy: CLLocationAccuracy
    private let refinementGrace: Duration
    private let acquisitionTimeout: Duration
    private let isInBackground: () -> Bool
    private let now: () -> Date
    private var appInBackground: Bool
    private var backgroundSession: Any?
    private var anchor: CLLocation?
    private var refresh: Task<Void, Never>?
    private var bestCandidateFix: CLLocation?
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

    // Reverse geocoding is rate-limited by Apple, so throttle by time + distance.
    private let geocoder = CLGeocoder()
    private var lastGeocodeAt: Date?
    private var lastGeocodeLocation: CLLocation?

    /// Called on every fresh fix (main actor).
    var onLocation: ((CLLocation) -> Void)?
    /// Log sink (line-oriented), main actor.
    var onLog: ((String) -> Void)?

    init(
        cacheFreshness: TimeInterval = 25,
        targetAccuracy: CLLocationAccuracy = 65,
        refinementGrace: Duration = .seconds(3),
        acquisitionTimeout: Duration = .seconds(10),
        isInBackground: @escaping () -> Bool = { UIApplication.shared.applicationState == .background },
        now: @escaping () -> Date = { Date() },
        initialAuthorization: CLAuthorizationStatus? = nil
    ) {
        self.cacheFreshness = cacheFreshness
        self.targetAccuracy = targetAccuracy
        self.refinementGrace = refinementGrace
        self.acquisitionTimeout = acquisitionTimeout
        self.isInBackground = isInBackground
        self.now = now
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
        guard let location else { return false }
        let current = referenceDate ?? now()
        return location.horizontalAccuracy >= 0
            && location.horizontalAccuracy <= targetAccuracy
            && abs(location.timestamp.timeIntervalSince(current)) < cacheFreshness
    }

    /// Arm location delivery for an active geotag-capable camera connection.
    /// In the foreground, GPS streams live updates. In the background, GPS stays
    /// off except for short one-shot acquisitions when the camera needs a fresh fix.
    /// We deliberately do **not** use significant-location-change monitoring so
    /// force-quitting never relaunches the app due to movement.
    func start() {
        guard !isArmed else { return }
        isArmed = true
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
    /// returns `false` when a one-shot acquisition has been started (or when
    /// waiting for the first foreground fix).
    @discardableResult
    func requestFixForCamera() -> Bool {
        guard isArmed else { return false }
        if !appInBackground {
            beginForegroundUpdates(reason: nil)
            if let location,
               location.horizontalAccuracy >= 0,
               abs(location.timestamp.timeIntervalSince(now())) < 30 {
                return true
            }
            return false
        }
        if hasFreshCachedFix() {
            return true
        }
        beginBackgroundAcquisition(reason: "camera request")
        return false
    }

    func stop() {
        isArmed = false
        isAwaitingBackgroundFix = false
        bestCandidateFix = nil
        cancelAcquisitionTimers()
        sleepUpdates(reason: nil)
    }

    func handleWillEnterForeground() {
        appInBackground = false
        cancelAcquisitionTimers()
        isAwaitingBackgroundFix = false
        bestCandidateFix = nil
        if isArmed {
            beginForegroundUpdates(reason: "foreground")
        } else {
            syncBackgroundLocationPolicy()
        }
    }

    func handleDidBecomeActive() {
        appInBackground = false
        if isArmed {
            beginForegroundUpdates(reason: "foreground")
        } else {
            syncBackgroundLocationPolicy()
        }
    }

    func handleDidEnterBackground() {
        appInBackground = true
        guard isArmed else {
            syncBackgroundLocationPolicy()
            return
        }
        if isAwaitingBackgroundFix {
            syncBackgroundLocationPolicy()
        } else if hasFreshCachedFix() {
            sleepUpdates(reason: "background idle")
        } else if isUpdating {
            beginBackgroundAcquisition(reason: nil)
        } else {
            syncBackgroundLocationPolicy()
        }
    }

    private func beginForegroundUpdates(reason: String?) {
        guard isArmed else { return }
        cancelAcquisitionTimers()
        isAwaitingBackgroundFix = false
        bestCandidateFix = nil
        let wasSleeping = !isUpdating
        beginLocationUpdatesIfNeeded(accuracy: kCLLocationAccuracyBest)
        if wasSleeping, isUpdating, let reason {
            onLog?("GPS resumed (\(reason)).")
        }
    }

    private func beginBackgroundAcquisition(reason: String?) {
        guard isArmed else { return }
        guard isAuthorizedForLocation else {
            syncBackgroundLocationPolicy()
            return
        }
        let wasAwaiting = isAwaitingBackgroundFix
        let wasSleeping = !isUpdating
        isAwaitingBackgroundFix = true
        if !wasAwaiting {
            bestCandidateFix = nil
        }
        beginLocationUpdatesIfNeeded(accuracy: kCLLocationAccuracyNearestTenMeters)
        if wasSleeping, isUpdating, let reason {
            onLog?("GPS resumed (\(reason)).")
        }
        if acquisitionTimeoutTask == nil {
            let timeout = acquisitionTimeout
            acquisitionTimeoutTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return
                }
                guard let self, self.isArmed, self.isAwaitingBackgroundFix else { return }
                if let candidate = self.bestCandidateFix {
                    self.deliverBackgroundFix(candidate)
                } else {
                    self.cancelAcquisitionTimers()
                    self.isAwaitingBackgroundFix = false
                    self.sleepUpdates(reason: "no fix")
                }
            }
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

    private func deliverBackgroundFix(_ fix: CLLocation) {
        cancelAcquisitionTimers()
        isAwaitingBackgroundFix = false
        bestCandidateFix = nil
        location = fix
        onLocation?(fix)
        reverseGeocodeIfNeeded(fix)
        if appInBackground {
            sleepUpdates(reason: "fix delivered")
        }
    }

    private func scheduleRefinementFlushIfNeeded() {
        guard refinementTask == nil else { return }
        let grace = refinementGrace
        refinementTask = Task { [weak self] in
            do {
                try await Task.sleep(for: grace)
            } catch {
                return
            }
            guard let self, self.isArmed, self.isAwaitingBackgroundFix,
                  let candidate = self.bestCandidateFix else { return }
            self.deliverBackgroundFix(candidate)
        }
    }

    private func cancelAcquisitionTimers() {
        acquisitionTimeoutTask?.cancel()
        acquisitionTimeoutTask = nil
        refinementTask?.cancel()
        refinementTask = nil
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

    // MARK: CLLocationManagerDelegate (delivered on the main queue)

    func handleAuthorizationChange(_ status: CLAuthorizationStatus) {
        authorization = status
        if status == .denied || status == .restricted {
            location = nil
            placeName = nil
            geocoder.cancelGeocode()
            cancelAcquisitionTimers()
            isAwaitingBackgroundFix = false
            bestCandidateFix = nil
            sleepUpdates(reason: nil)
            return
        }
        syncBackgroundLocationPolicy()
        guard isArmed, isAuthorizedForLocation else { return }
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

        if isAwaitingBackgroundFix {
            let age = abs(latest.timestamp.timeIntervalSince(current))
            if age >= cacheFreshness {
                return
            }
            if let previous = location, latest.timestamp <= previous.timestamp {
                return
            }
            if latest.horizontalAccuracy <= targetAccuracy {
                deliverBackgroundFix(latest)
            } else {
                if bestCandidateFix == nil || latest.horizontalAccuracy < bestCandidateFix!.horizontalAccuracy {
                    bestCandidateFix = latest
                }
                scheduleRefinementFlushIfNeeded()
            }
            return
        }

        adapt(to: latest)
        location = latest
        onLocation?(latest)
        reverseGeocodeIfNeeded(latest)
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
        // Skip if we geocoded recently and haven't moved far, or a request is in flight.
        if let last = lastGeocodeLocation, let at = lastGeocodeAt,
           location.distance(from: last) < 75, Date().timeIntervalSince(at) < 60 {
            return
        }
        guard !geocoder.isGeocoding else { return }
        lastGeocodeAt = Date()
        lastGeocodeLocation = location

        geocoder.reverseGeocodeLocation(location) { [weak self] placemarks, _ in
            guard let placemark = placemarks?.first else { return }
            let name = LocationService.shortAddress(from: placemark)
            Task { @MainActor [weak self] in self?.placeName = name }
        }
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
