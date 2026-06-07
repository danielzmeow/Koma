//
//  GeotagActivityAttributes.swift
//  Koko
//
//  Shared between the app and the Live Activity widget extension.
//  When you create the widget target, add THIS file to its target membership.
//

import ActivityKit
import Foundation

@available(iOS 16.1, *)
struct GeotagActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var cameraName: String
        var isConnected: Bool
        var latitude: Double?
        var longitude: Double?
        var placeName: String?
        var lastSync: Date?
        var syncCount: Int

        init(
            cameraName: String = "Camera",
            isConnected: Bool = false,
            latitude: Double? = nil,
            longitude: Double? = nil,
            placeName: String? = nil,
            lastSync: Date? = nil,
            syncCount: Int = 0
        ) {
            self.cameraName = cameraName
            self.isConnected = isConnected
            self.latitude = latitude
            self.longitude = longitude
            self.placeName = placeName
            self.lastSync = lastSync
            self.syncCount = syncCount
        }
    }
}
