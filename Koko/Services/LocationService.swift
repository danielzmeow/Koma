//
//  LocationService.swift
//  Koko
//
//  CoreLocation wrapper providing a fresh WGS-84 fix in the foreground and
//  background. Targets iOS 16; opportunistically uses the iOS 17+ background
//  session APIs when available.
//

import Combine
import CoreLocation
import Foundation

@MainActor
final class LocationService: NSObject, ObservableObject, CLLocationManagerDelegate {
    /// Most recent location fix (WGS-84, as delivered by CoreLocation).
    @Published private(set) var location: CLLocation?
    @Published private(set) var authorization: CLAuthorizationStatus
    /// Human-readable place name for the current fix (reverse-geocoded).
    @Published private(set) var placeName: String?

    private let manager = CLLocationManager()
    private var backgroundSession: Any?

    // Reverse geocoding is rate-limited by Apple, so throttle by time + distance.
    private let geocoder = CLGeocoder()
    private var lastGeocodeAt: Date?
    private var lastGeocodeLocation: CLLocation?

    /// Called on every fresh fix (main actor).
    var onLocation: ((CLLocation) -> Void)?

    override init() {
        authorization = CLLocationManager().authorizationStatus
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .otherNavigation
    }

    func requestAuthorization() {
        manager.requestAlwaysAuthorization()
    }

    func start() {
        // Background updates require the "location" UIBackgroundMode + Always (or WhenInUse) auth.
        if authorization == .authorizedAlways || authorization == .authorizedWhenInUse {
            manager.allowsBackgroundLocationUpdates = true
        }
        manager.startUpdatingLocation()
        manager.startMonitoringSignificantLocationChanges()
        startBackgroundSessionIfAvailable()
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.stopMonitoringSignificantLocationChanges()
        if #available(iOS 17.0, *), let session = backgroundSession as? CLBackgroundActivitySession {
            session.invalidate()
        }
        backgroundSession = nil
    }

    private func startBackgroundSessionIfAvailable() {
        if #available(iOS 17.0, *), backgroundSession == nil {
            backgroundSession = CLBackgroundActivitySession()
        }
    }

    // MARK: CLLocationManagerDelegate (delivered on the main queue)

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        MainActor.assumeIsolated {
            authorization = manager.authorizationStatus
            if authorization == .authorizedAlways || authorization == .authorizedWhenInUse {
                self.manager.allowsBackgroundLocationUpdates = true
            }
        }
    }

    nonisolated func locationManager(_: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        MainActor.assumeIsolated {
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
            Task { @MainActor in self?.placeName = name }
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
        if parts.isEmpty { return p.name ?? "Unknown location" }
        return parts.prefix(2).joined(separator: ", ")
    }

    nonisolated func locationManager(_: CLLocationManager, didFailWithError error: Error) {
        // Transient failures are expected (e.g. no fix yet); swallow quietly.
        _ = error
    }
}
