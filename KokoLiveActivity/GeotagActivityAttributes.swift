//
//  GeotagActivityAttributes.swift
//  KokoLiveActivity
//
//  ⚠️ This MUST stay byte-for-byte identical to
//  `Koko/Activity/GeotagActivityAttributes.swift` in the app target.
//  ActivityKit matches the app's activity to this widget by the attributes'
//  type name + ContentState shape, so the two copies must agree.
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
