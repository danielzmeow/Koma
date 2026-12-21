//
//  GeotagActivityAttributes.swift
//  Koko
//
//  Single source of truth shared between the Koko app target and the
//  KokoLiveActivityExtension widget target.
//

import ActivityKit
import Foundation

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
        case .ready: return "Tagging"
        case .searching: return "Searching"
        case .connecting: return "Connecting"
        case .disconnected: return "Away"
        case .bluetoothOff: return "BT Off"
        case .unauthorized: return "Blocked"
        case .paused: return "Paused"
        }
    }

    /// Short status token used in the Dynamic Island compact trailing slot when not actively tagging.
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
        case .ready: return "Locating…"
        case .searching: return "Looking for camera…"
        case .connecting: return "Negotiating geotag link…"
        case .disconnected: return "Camera out of range"
        case .bluetoothOff: return "Turn on Bluetooth in Control Center"
        case .unauthorized: return "Allow Bluetooth access in Settings"
        case .paused: return "Geotagging paused"
        }
    }

    /// Whether the Lock Screen / Dynamic Island should show the Pause/Resume toggle button.
    public var supportsToggleAction: Bool {
        switch self {
        case .bluetoothOff, .unauthorized:
            return false
        case .ready, .searching, .connecting, .disconnected, .paused:
            return true
        }
    }
}

/// Camera manufacturer mark displayed inline beside the model name.
public nonisolated enum GeotagActivityBrand: String, Codable, Hashable, Sendable, CaseIterable {
    case fujifilm
    case sony
    case canon
    case generic

    public var logoAssetName: String? {
        switch self {
        case .fujifilm: return "BrandLogoFujifilm"
        case .sony: return "BrandLogoSony"
        case .canon: return "BrandLogoCanon"
        case .generic: return nil
        }
    }
}

@available(iOS 16.1, *)
public nonisolated struct GeotagActivityAttributes: ActivityAttributes, Sendable {
    public nonisolated struct ContentState: Codable, Hashable, Sendable {
        public var cameraName: String
        public var brand: GeotagActivityBrand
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
            cameraName: String = "Camera",
            brand: GeotagActivityBrand = .generic,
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
            self.brand = brand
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

        public var isConnected: Bool { status == .ready }
        public var hasCoordinates: Bool { latitude != nil && longitude != nil }

        /// Compact model identifier tailored for the narrow Dynamic Island compact trailing slot.
        public var compactModelLabel: String {
            var label = modelTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            label = label.replacingOccurrences(of: "EOS ", with: "")
            label = label.replacingOccurrences(of: "Mark II", with: "II")
            label = label.replacingOccurrences(of: "Mark III", with: "III")
            label = label.replacingOccurrences(of: "ILCE-", with: "α")
            if label.count <= 7 { return label }
            return String(label.prefix(7))
        }
    }

    public init() {}
}
