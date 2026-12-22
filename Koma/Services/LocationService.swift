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

        /// `Always` uses `allowsBackgroundLocationUpdates` directly without a blue pill.
        /// `WhenInUse` uses `CLBackgroundActivitySession` (which must be created in the
        /// foreground, then kept alive while backgrounded until location stops).
        static func resolve(
            authorization: CLAuthorizationStatus,
            isRunning: Bool,
            inBackground: Bool
        ) -> BackgroundPolicy {
            guard isRunning else {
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
                    allowsBackgroundUpdates: true,
                    showsBackgroundIndicator: false,
                    keepBackgroundActivitySession: false,
                    createBackgroundActivitySession: false
                )
            case .authorizedWhenInUse:
                return BackgroundPolicy(
                    allowsBackgroundUpdates: true,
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

    private let manager = CLLocationManager()
    private let idleTimeout: Duration
    private let isInBackground: () -> Bool
    private var backgroundSession: Any?
    private var anchor: CLLocation?
    private var refresh: Task<Void, Never>?
    private var idleSleepTask: Task<Void, Never>?
    private var lifecycleCancellables: Set<AnyCancellable> = []

    // Limit stationary callbacks but periodically reacquire a fix before it expires.
    private func adapt(to fix: CLLocation) {
        guard isUpdating else { return }
        if fix.horizontalAccuracy > 30 || fix.speed > 1 || anchor.map({ fix.distance(from: $0) > 15 }) != false {
            anchor = fix
            manager.distanceFilter = kCLDistanceFilterNone
            refresh?.cancel()
            refresh = nil
        } else if let anchor, fix.timestamp.timeIntervalSince(anchor.timestamp) >= 90, refresh == nil {
            manager.distanceFilter = 10
            refresh = Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let self else { return }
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
        idleTimeout: Duration = .seconds(45),
        isInBackground: @escaping () -> Bool = { UIApplication.shared.applicationState == .background }
    ) {
        self.idleTimeout = idleTimeout
        self.isInBackground = isInBackground
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .otherNavigation
        manager.showsBackgroundLocationIndicator = false

        NotificationCenter.default
            .publisher(for: UIApplication.willEnterForegroundNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.handleWillEnterForeground()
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

    /// Arm location delivery for an active geotag-capable camera connection and
    /// open an initial demand window. In the background, GPS automatically sleeps
    /// after `idleTimeout` without camera `locationRequest` traffic and wakes on
    /// the next request. We deliberately do **not** use significant-location-change
    /// monitoring so force-quitting never relaunches the app due to movement.
    func start() {
        guard !isArmed else { return }
        isArmed = true
        wakeForDemand(reason: nil)
    }

    /// Wake GPS (if sleeping) and extend the background demand window when the
    /// camera actively requests a geotag fix.
    func requestFixWindow() {
        guard isArmed else { return }
        wakeForDemand(reason: "camera request")
    }

    func stop() {
        guard isArmed || isUpdating else { return }
        isArmed = false
        cancelIdleSleep()
        sleepUpdates(reason: nil)
    }

    func handleWillEnterForeground() {
        cancelIdleSleep()
        if isArmed {
            wakeForDemand(reason: "foreground")
        } else {
            syncBackgroundLocationPolicy()
        }
    }

    func handleDidEnterBackground() {
        syncBackgroundLocationPolicy()
        if isArmed, isUpdating {
            scheduleIdleSleep()
        }
    }

    private func wakeForDemand(reason: String?) {
        guard isArmed else { return }
        let wasSleeping = !isUpdating
        beginLocationUpdatesIfNeeded()
        if wasSleeping, let reason {
            onLog?("GPS resumed (\(reason)).")
        }
        if isInBackground() {
            scheduleIdleSleep()
        } else {
            cancelIdleSleep()
        }
    }

    private func beginLocationUpdatesIfNeeded() {
        guard !isUpdating else {
            syncBackgroundLocationPolicy()
            return
        }
        isUpdating = true
        syncBackgroundLocationPolicy()
        manager.startUpdatingLocation()
    }

    private func sleepUpdates(reason: String?) {
        guard isUpdating else {
            syncBackgroundLocationPolicy()
            return
        }
        isUpdating = false
        refresh?.cancel()
        refresh = nil
        anchor = nil
        manager.distanceFilter = kCLDistanceFilterNone
        manager.stopUpdatingLocation()
        syncBackgroundLocationPolicy()
        if let reason {
            onLog?("GPS paused (\(reason)).")
        }
    }

    private func scheduleIdleSleep() {
        idleSleepTask?.cancel()
        let timeout = idleTimeout
        idleSleepTask = Task { [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard let self, self.isArmed, self.isUpdating, self.isInBackground() else { return }
            self.sleepUpdates(reason: "camera idle")
        }
    }

    private func cancelIdleSleep() {
        idleSleepTask?.cancel()
        idleSleepTask = nil
    }

    private func syncBackgroundLocationPolicy() {
        let policy = BackgroundPolicy.resolve(
            authorization: authorization,
            isRunning: isUpdating,
            inBackground: isInBackground()
        )
        manager.allowsBackgroundLocationUpdates = policy.allowsBackgroundUpdates
        manager.showsBackgroundLocationIndicator = policy.showsBackgroundIndicator

        if !policy.keepBackgroundActivitySession {
            invalidateBackgroundSession()
        } else if policy.createBackgroundActivitySession, backgroundSession == nil {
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

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            authorization = manager.authorizationStatus
            if authorization == .denied || authorization == .restricted {
                location = nil
                placeName = nil
                geocoder.cancelGeocode()
            }
            syncBackgroundLocationPolicy()
        }
    }

    nonisolated func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last, latest.horizontalAccuracy >= 0, abs(latest.timestamp.timeIntervalSinceNow) < 30 else { return }
        MainActor.assumeIsolated {
            guard isUpdating else { return }
            adapt(to: latest)
            location = latest
            onLocation?(latest)
            reverseGeocodeIfNeeded(latest)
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
        // Transient failures are expected (e.g. no fix yet); swallow quietly.
        _ = error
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
