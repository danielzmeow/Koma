//
//  LiveActivityController.swift
//  Koko
//
//  App-side control of the geotag Live Activity. The public API uses only
//  primitive types so callers need no availability checks; everything is gated
//  internally to iOS 16.1+ and no-ops gracefully when the widget extension
//  isn't present yet.
//

import ActivityKit
import Foundation

@MainActor
final class LiveActivityController {
    /// Stored as `Any` to avoid referencing the iOS 16.1 `Activity` type in a
    /// stored property on a non-availability-gated type.
    private var activityBox: Any?

    func start(cameraName: String) {
        guard #available(iOS 16.2, *) else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        // Adopt an activity that's already running (e.g. one started by a
        // previous launch or a background relaunch for BLE state restoration).
        // Without this we'd orphan the visible card and start a duplicate that
        // the user never sees — leaving the old one frozen on "Waiting".
        if let existing = Activity<GeotagActivityAttributes>.activities.first {
            activityBox = existing
            return
        }
        guard activityBox == nil else { return }

        let state = GeotagActivityAttributes.ContentState(cameraName: cameraName)
        do {
            activityBox = try Activity.request(
                attributes: GeotagActivityAttributes(),
                content: ActivityContent(state: state, staleDate: nil)
            )
        } catch {
            print("🔴 Live Activity start failed: \(error)")
        }
    }

    func update(
        cameraName: String,
        isConnected: Bool,
        latitude: Double?,
        longitude: Double?,
        placeName: String?,
        lastSync: Date?,
        syncCount: Int
    ) {
        guard #available(iOS 16.2, *) else { return }
        guard let activity = activityBox as? Activity<GeotagActivityAttributes> else { return }
        let state = GeotagActivityAttributes.ContentState(
            cameraName: cameraName,
            isConnected: isConnected,
            latitude: latitude,
            longitude: longitude,
            placeName: placeName,
            lastSync: lastSync,
            syncCount: syncCount
        )
        // While connected the data is always live; once the camera drops we let
        // the system fade the card as "stale" shortly after the last sync so the
        // user isn't shown coordinates that may be minutes old.
        let staleDate: Date? = isConnected
            ? nil
            : (lastSync.map { $0.addingTimeInterval(90) } ?? Date())
        Task { await activity.update(ActivityContent(state: state, staleDate: staleDate)) }
    }

    func end() {
        guard #available(iOS 16.2, *) else { activityBox = nil; return }
        let activity = activityBox as? Activity<GeotagActivityAttributes>
        activityBox = nil
        Task {
            await activity?.end(nil, dismissalPolicy: .immediate)
            for running in Activity<GeotagActivityAttributes>.activities {
                await running.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}
