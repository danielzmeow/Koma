//
//  LiveActivityController.swift
//  Koko
//
//  App-side control of the geotag Live Activity.
//  Handles adoption across BLE state restoration, ActivityKit update throttling
//  and deduplication, and system/user dismissal tracking via activityStateUpdates.
//

import ActivityKit
import Foundation

@MainActor
final class LiveActivityController {
    /// Stored as `Any` so callers need no iOS 16.2 availability checks.
    private var sessionBox: Any?

    func start(
        cameraName: String,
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
        guard #available(iOS 16.2, *) else { return }
        let state = GeotagActivityAttributes.ContentState(
            cameraName: cameraName,
            brand: brand,
            modelTitle: modelTitle,
            status: status,
            latitude: latitude,
            longitude: longitude,
            altitude: altitude,
            horizontalAccuracy: horizontalAccuracy,
            placeName: placeName,
            lastSync: lastSync,
            syncCount: syncCount
        )
        session().start(initialState: state)
    }

    func adoptIfRunning(
        cameraName: String,
        brand: GeotagActivityBrand = .generic,
        modelTitle: String? = nil,
        status: GeotagActivityStatus,
        latitude: Double? = nil,
        longitude: Double? = nil,
        altitude: Double? = nil,
        horizontalAccuracy: Double? = nil,
        placeName: String? = nil,
        lastSync: Date? = nil,
        syncCount: Int = 0
    ) {
        guard #available(iOS 16.2, *) else { return }
        let state = GeotagActivityAttributes.ContentState(
            cameraName: cameraName,
            brand: brand,
            modelTitle: modelTitle,
            status: status,
            latitude: latitude,
            longitude: longitude,
            altitude: altitude,
            horizontalAccuracy: horizontalAccuracy,
            placeName: placeName,
            lastSync: lastSync,
            syncCount: syncCount
        )
        session().adoptIfRunning(state: state)
    }

    func update(
        cameraName: String,
        brand: GeotagActivityBrand = .generic,
        modelTitle: String? = nil,
        status: GeotagActivityStatus,
        latitude: Double?,
        longitude: Double?,
        altitude: Double?,
        horizontalAccuracy: Double?,
        placeName: String?,
        lastSync: Date?,
        syncCount: Int,
        force: Bool = false
    ) {
        guard #available(iOS 16.2, *) else { return }
        let state = GeotagActivityAttributes.ContentState(
            cameraName: cameraName,
            brand: brand,
            modelTitle: modelTitle,
            status: status,
            latitude: latitude,
            longitude: longitude,
            altitude: altitude,
            horizontalAccuracy: horizontalAccuracy,
            placeName: placeName,
            lastSync: lastSync,
            syncCount: syncCount
        )
        session().update(state, force: force)
    }

    func end() {
        guard #available(iOS 16.2, *) else {
            sessionBox = nil
            return
        }
        session().end()
    }

    @available(iOS 16.2, *)
    private func session() -> LiveActivitySession {
        if let existing = sessionBox as? LiveActivitySession {
            return existing
        }
        let created = LiveActivitySession()
        sessionBox = created
        return created
    }
}

@available(iOS 16.2, *)
@MainActor
private final class LiveActivitySession {
    private var activity: Activity<GeotagActivityAttributes>?
    private var lastSentState: GeotagActivityAttributes.ContentState?
    private var pendingState: GeotagActivityAttributes.ContentState?
    private var lastUpdateAt: Date?
    private var stateObservationTask: Task<Void, Never>?
    private var deferredUpdateTask: Task<Void, Never>?

    /// Coalesce routine 1Hz GPS telemetry updates so we stay comfortably within
    /// ActivityKit's update budget while pushing state/place changes immediately.
    private let minTelemetryInterval: TimeInterval = 4.0

    func start(initialState: GeotagActivityAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        if let adopted = adoptExistingActivity() {
            activity = adopted
            update(initialState, force: true)
            return
        }

        if let current = activity, current.activityState == .active || current.activityState == .stale {
            update(initialState, force: true)
            return
        }

        let content = ActivityContent(state: initialState, staleDate: staleDate(for: initialState))
        do {
            let created = try Activity.request(
                attributes: GeotagActivityAttributes(),
                content: content,
                pushType: nil
            )
            activity = created
            lastSentState = initialState
            lastUpdateAt = Date()
            observeLifecycle(of: created)
        } catch {
            print("🔴 Live Activity start failed: \(error)")
        }
    }

    func adoptIfRunning(state: GeotagActivityAttributes.ContentState) {
        guard let adopted = adoptExistingActivity() else { return }
        activity = adopted
        update(state, force: true)
    }

    func update(_ state: GeotagActivityAttributes.ContentState, force: Bool = false) {
        if activity == nil {
            activity = adoptExistingActivity()
        }
        guard let activity, activity.activityState == .active || activity.activityState == .stale else {
            clearReferences()
            return
        }

        if !force, state == lastSentState {
            return
        }

        let now = Date()
        let elapsed = lastUpdateAt.map { now.timeIntervalSince($0) } ?? .greatestFiniteMagnitude
        let highPriority = isHighPriorityChange(from: lastSentState, to: state)

        if force || highPriority || elapsed >= minTelemetryInterval {
            deferredUpdateTask?.cancel()
            deferredUpdateTask = nil
            pendingState = nil
            push(state, to: activity)
        } else {
            pendingState = state
            guard deferredUpdateTask == nil else { return }
            let delay = max(0.25, minTelemetryInterval - elapsed)
            deferredUpdateTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.flushPendingUpdate()
            }
        }
    }

    func end() {
        let current = activity
        clearReferences()
        Task {
            if let current {
                await current.end(nil, dismissalPolicy: .immediate)
            }
            for running in Activity<GeotagActivityAttributes>.activities {
                await running.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    // MARK: Internals

    private func adoptExistingActivity() -> Activity<GeotagActivityAttributes>? {
        let running = Activity<GeotagActivityAttributes>.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }
        guard let primary = running.first else { return nil }
        if running.count > 1 {
            let extras = Array(running.dropFirst())
            Task {
                for duplicate in extras {
                    await duplicate.end(nil, dismissalPolicy: .immediate)
                }
            }
        }
        if activity?.id != primary.id {
            observeLifecycle(of: primary)
        }
        return primary
    }

    private func observeLifecycle(of target: Activity<GeotagActivityAttributes>) {
        stateObservationTask?.cancel()
        let targetID = target.id
        stateObservationTask = Task { [weak self] in
            for await state in target.activityStateUpdates {
                if state == .dismissed || state == .ended {
                    if self?.activity?.id == targetID {
                        self?.clearReferences()
                    }
                    break
                }
            }
        }
    }

    private func flushPendingUpdate() {
        deferredUpdateTask = nil
        guard let next = pendingState,
              let activity,
              activity.activityState == .active || activity.activityState == .stale else {
            pendingState = nil
            return
        }
        pendingState = nil
        if next != lastSentState {
            push(next, to: activity)
        }
    }

    private func push(
        _ state: GeotagActivityAttributes.ContentState,
        to target: Activity<GeotagActivityAttributes>
    ) {
        lastSentState = state
        lastUpdateAt = Date()
        let content = ActivityContent(state: state, staleDate: staleDate(for: state))
        Task {
            await target.update(content)
        }
    }

    private func isHighPriorityChange(
        from old: GeotagActivityAttributes.ContentState?,
        to new: GeotagActivityAttributes.ContentState
    ) -> Bool {
        guard let old else { return true }
        return old.status != new.status
            || old.cameraName != new.cameraName
            || old.brand != new.brand
            || old.modelTitle != new.modelTitle
            || old.placeName != new.placeName
            || old.hasCoordinates != new.hasCoordinates
    }

    private func staleDate(for state: GeotagActivityAttributes.ContentState) -> Date? {
        switch state.status {
        case .disconnected:
            return (state.lastSync ?? Date()).addingTimeInterval(120)
        case .ready, .searching, .connecting, .bluetoothOff, .unauthorized, .paused:
            return nil
        }
    }

    private func clearReferences() {
        deferredUpdateTask?.cancel()
        deferredUpdateTask = nil
        stateObservationTask?.cancel()
        stateObservationTask = nil
        activity = nil
        lastSentState = nil
        pendingState = nil
    }
}
