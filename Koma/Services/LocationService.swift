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

    private let manager = CLLocationManager()
    private var backgroundSession: Any?
    private var isRunning = false
    private var anchor: CLLocation?
    private var refresh: Task<Void, Never>?
    private var foregroundCancellable: AnyCancellable?

    // Limit stationary callbacks but periodically reacquire a fix before it expires.
    private func adapt(to fix: CLLocation) {
        guard isRunning else { return }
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

    override init() {
        authorization = manager.authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .otherNavigation
        manager.showsBackgroundLocationIndicator = false

        foregroundCancellable = NotificationCenter.default
            .publisher(for: UIApplication.willEnterForegroundNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncBackgroundLocationPolicy()
            }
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

    /// Begin delivering fixes. Idempotent — safe to call whenever the camera
    /// connects. We deliberately do **not** use significant-location-change
    /// monitoring: that would relaunch the app after a force-quit just because
    /// the user moved. Instead the camera's BLE state restoration wakes us when
    /// the camera reappears, and location only runs while a camera is connected.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        syncBackgroundLocationPolicy()
        manager.startUpdatingLocation()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        refresh?.cancel()
        refresh = nil
        anchor = nil
        manager.distanceFilter = kCLDistanceFilterNone
        manager.stopUpdatingLocation()
        syncBackgroundLocationPolicy()
    }

    private func syncBackgroundLocationPolicy() {
        let inBackground = UIApplication.shared.applicationState == .background
        let policy = BackgroundPolicy.resolve(
            authorization: authorization,
            isRunning: isRunning,
            inBackground: inBackground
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
            guard isRunning else { return }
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
