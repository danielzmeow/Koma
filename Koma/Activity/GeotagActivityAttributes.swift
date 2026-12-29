//
//  GeotagActivityAttributes.swift
//  Koma
//
//  Single source of truth shared between the Koma app target and the
//  KomaLiveActivityExtension widget target.
//

import ActivityKit
import Foundation

nonisolated enum GPSQuality: Equatable {
    case waiting, stationary, stale, imprecise, tagging

    static let freshnessLimit: TimeInterval = 60
    // Allow time for the next camera request, fix acquisition, and ATT acknowledgement.
    static let stationaryGrace: TimeInterval = 25

    init(sync: Date?, fix: Date?, accuracy: Double?, stationaryUntil: Date?, now: Date = .now) {
        guard let deadline = Self.staleDate(sync: sync, fix: fix, stationaryUntil: stationaryUntil) else {
            self = .waiting
            return
        }
        if now >= deadline { self = .stale }
        else if stationaryUntil != nil { self = .stationary }
        else if let accuracy, accuracy > 50 { self = .imprecise }
        else { self = .tagging }
    }

    static func staleDate(sync: Date?, fix: Date?, stationaryUntil: Date?) -> Date? {
        guard let sync else { return nil }
        if let stationaryUntil {
            return stationaryUntil.addingTimeInterval(stationaryGrace)
        }
        return min(fix ?? sync, sync).addingTimeInterval(freshnessLimit)
    }

    var isWarning: Bool {
        self != .tagging && self != .stationary
    }

    var label: String {
        switch self {
        case .waiting: String(localized: "Waiting for GPS")
        case .stationary: String(localized: "Stationary")
        case .stale: String(localized: "GPS Stale")
        case .imprecise: String(localized: "Low Accuracy")
        case .tagging: String(localized: "Tagging")
        }
    }
}

nonisolated struct AcknowledgedStationaryWindow {
    private(set) var deadline: Date?

    mutating func update(plannedUntil: Date?, supportingFixAt: Date?, acknowledgedFixAt: Date?) {
        guard let plannedUntil, let supportingFixAt, let acknowledgedFixAt else {
            deadline = nil
            return
        }
        // A new rest cannot extend the display deadline until the camera has its fix.
        if acknowledgedFixAt >= supportingFixAt {
            deadline = plannedUntil
        }
    }
}

/// High-level geotagging state rendered by the Lock Screen card and Dynamic Island.
public nonisolated enum GeotagActivityStatus: String, Codable, Hashable, Sendable, CaseIterable {
    case ready
    case gpsUnavailable
    case searching
    case connecting
    case disconnected
    case bluetoothOff
    case unauthorized
    case paused

    public var label: String {
        switch self {
        case .ready: return String(localized: "Tagging")
        case .gpsUnavailable: return String(localized: "No GPS")
        case .searching: return String(localized: "Searching")
        case .connecting: return String(localized: "Connecting")
        case .disconnected: return String(localized: "Away")
        case .bluetoothOff: return String(localized: "BT Off")
        case .unauthorized: return String(localized: "Blocked")
        case .paused: return String(localized: "Paused")
        }
    }

    public var compactBadge: String? {
        switch self {
        case .ready: return nil
        case .gpsUnavailable: return "NO GPS"
        case .searching: return "SCAN"
        case .connecting: return "LINK"
        case .disconnected: return "AWAY"
        case .bluetoothOff: return "OFF"
        case .unauthorized: return "LOCK"
        case .paused: return "HOLD"
        }
    }

    public var symbolName: String {
        switch self {
        case .ready: return "location.fill"
        case .gpsUnavailable: return "location.slash"
        case .searching: return "dot.radiowaves.left.and.right"
        case .connecting: return "antenna.radiowaves.left.and.right"
        case .disconnected: return "location.slash"
        case .bluetoothOff, .unauthorized: return "exclamationmark.triangle.fill"
        case .paused: return "pause.fill"
        }
    }

    public var placeSymbolName: String {
        switch self {
        case .ready: return "mappin.and.ellipse"
        case .gpsUnavailable: return "location.slash"
        case .searching: return "dot.radiowaves.left.and.right"
        case .connecting: return "antenna.radiowaves.left.and.right"
        case .disconnected: return "mappin.slash"
        case .bluetoothOff: return "antenna.radiowaves.left.and.right.slash"
        case .unauthorized: return "exclamationmark.triangle.fill"
        case .paused: return "pause.circle"
        }
    }

    public var fallbackHint: String {
        switch self {
        case .ready: return String(localized: "Locating…")
        case .gpsUnavailable: return String(localized: "Enable Location Sync on camera")
        case .searching: return String(localized: "Looking for camera…")
        case .connecting: return String(localized: "Negotiating geotag link…")
        case .disconnected: return String(localized: "Camera out of range")
        case .bluetoothOff: return String(localized: "Turn on Bluetooth in Control Center")
        case .unauthorized: return String(localized: "Allow Bluetooth access in Settings")
        case .paused: return String(localized: "Geotagging paused")
        }
    }

    public var supportsToggleAction: Bool {
        switch self {
        case .gpsUnavailable, .bluetoothOff, .unauthorized:
            return false
        case .ready, .searching, .connecting, .disconnected, .paused:
            return true
        }
    }
}

public nonisolated struct GeotagActivityAttributes: ActivityAttributes, Sendable {
    public nonisolated struct ContentState: Codable, Hashable, Sendable {
        public var cameraName: String
        public var modelTitle: String
        public var status: GeotagActivityStatus
        public var latitude: Double?
        public var longitude: Double?
        public var altitude: Double?
        public var horizontalAccuracy: Double?
        public var placeName: String?
        public var lastSync: Date?
        public var fixTimestamp: Date?
        public var stationaryUntil: Date?
        public var syncCount: Int

        public init(
            cameraName: String = "FUJIFILM Camera",
            modelTitle: String? = nil,
            status: GeotagActivityStatus = .searching,
            latitude: Double? = nil,
            longitude: Double? = nil,
            altitude: Double? = nil,
            horizontalAccuracy: Double? = nil,
            placeName: String? = nil,
            lastSync: Date? = nil,
            fixTimestamp: Date? = nil,
            stationaryUntil: Date? = nil,
            syncCount: Int = 0
        ) {
            self.cameraName = cameraName
            self.modelTitle = modelTitle ?? cameraName
            self.status = status
            self.latitude = latitude
            self.longitude = longitude
            self.altitude = altitude
            self.horizontalAccuracy = horizontalAccuracy
            self.placeName = placeName
            self.lastSync = lastSync
            self.fixTimestamp = fixTimestamp
            self.stationaryUntil = stationaryUntil
            self.syncCount = syncCount
        }

        func gpsQuality(at date: Date = .now) -> GPSQuality {
            GPSQuality(
                sync: lastSync,
                fix: fixTimestamp,
                accuracy: horizontalAccuracy,
                stationaryUntil: stationaryUntil,
                now: date
            )
        }

        var gpsStaleDate: Date? {
            GPSQuality.staleDate(sync: lastSync, fix: fixTimestamp, stationaryUntil: stationaryUntil)
        }

        public var isConnected: Bool { status == .ready }
        public var hasCoordinates: Bool { latitude != nil && longitude != nil }

        public var compactModelLabel: String {
            let label = modelTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if label.count <= 7 { return label }
            return String(label.prefix(7))
        }
    }

    public init() {}
}
