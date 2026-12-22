//
//  GeotagActivityAttributes.swift
//  Koma
//
//  Single source of truth shared between the Koma app target and the
//  KomaLiveActivityExtension widget target.
//

import ActivityKit
import Foundation

nonisolated enum GPSQuality {
    case waiting, stale, imprecise, tagging

    init(sync: Date?, accuracy: Double?, now: Date = .now) {
        guard let sync else { self = .waiting; return }
        if now.timeIntervalSince(sync) >= 60 { self = .stale }
        else if let accuracy, accuracy > 50 { self = .imprecise }
        else { self = .tagging }
    }

    var label: String {
        switch self {
        case .waiting: String(localized: "Waiting for GPS")
        case .stale: String(localized: "GPS Stale")
        case .imprecise: String(localized: "Low Accuracy")
        case .tagging: String(localized: "Tagging")
        }
    }
}

/// High-level geotagging state rendered by the Lock Screen card and Dynamic Island.
public nonisolated enum GeotagActivityStatus: String, Codable, Hashable, Sendable, CaseIterable {
    case ready
    case searching
    case connecting
    case disconnected
    case bluetoothOff
    case unauthorized
    case paused

    public var label: String {
        switch self {
        case .ready: return String(localized: "Tagging")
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
        case .bluetoothOff, .unauthorized:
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
            self.syncCount = syncCount
        }

        var displayLabel: String {
            status == .ready ? GPSQuality(sync: lastSync, accuracy: horizontalAccuracy).label : status.label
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
