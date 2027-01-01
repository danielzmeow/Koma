//
//  LiveActivityController.swift
//  Koma
//
//  App-side control of the geotag Live Activity.
//

import ActivityKit
import Combine
import Foundation

enum LiveActivityDismissalReason: Equatable {
    case external
    case userToggledOff
}

enum LiveActivityLifecycleState: Equatable, Sendable {
    case active
    case stale
    case dismissed
    case ended
}

@MainActor
protocol LiveActivityHandle: AnyObject {
    var id: String { get }
    var currentState: LiveActivityLifecycleState { get }
    func update(state: GeotagActivityAttributes.ContentState, staleDate: Date?) async
    func endImmediately() async
    func stateUpdates() -> AsyncStream<LiveActivityLifecycleState>
}

@MainActor
protocol LiveActivityBackend: AnyObject {
    var areActivitiesEnabled: Bool { get }
    func activeActivities() -> [any LiveActivityHandle]
    func request(
        state: GeotagActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> any LiveActivityHandle
}

@MainActor
private final class SystemLiveActivityHandle: LiveActivityHandle {
    private let activity: Activity<GeotagActivityAttributes>

    init(_ activity: Activity<GeotagActivityAttributes>) {
        self.activity = activity
    }

    var id: String { activity.id }

    var currentState: LiveActivityLifecycleState {
        Self.map(activity.activityState)
    }

    func update(state: GeotagActivityAttributes.ContentState, staleDate: Date?) async {
        let content = ActivityContent(state: state, staleDate: staleDate)
        await activity.update(content)
    }

    func endImmediately() async {
        await activity.end(nil, dismissalPolicy: .immediate)
    }

    func stateUpdates() -> AsyncStream<LiveActivityLifecycleState> {
        let activity = self.activity
        return AsyncStream { continuation in
            let task = Task {
                for await state in activity.activityStateUpdates {
                    continuation.yield(Self.map(state))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private static func map(_ state: ActivityState) -> LiveActivityLifecycleState {
        switch state {
        case .active: return .active
        case .stale: return .stale
        case .dismissed: return .dismissed
        case .ended: return .ended
        case .pending: return .active
        @unknown default: return .ended
        }
    }
}

@MainActor
private final class SystemLiveActivityBackend: LiveActivityBackend {
    var areActivitiesEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    func activeActivities() -> [any LiveActivityHandle] {
        Activity<GeotagActivityAttributes>.activities.compactMap { activity in
            switch activity.activityState {
            case .active, .stale, .pending:
                return SystemLiveActivityHandle(activity)
            case .dismissed, .ended:
                return nil
            @unknown default:
                return nil
            }
        }
    }

    func request(
        state: GeotagActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> any LiveActivityHandle {
        let content = ActivityContent(state: state, staleDate: staleDate)
        let created = try Activity.request(
            attributes: GeotagActivityAttributes(),
            content: content,
            pushType: nil
        )
        return SystemLiveActivityHandle(created)
    }
}

@MainActor
final class LiveActivityController: ObservableObject {
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var areActivitiesEnabled: Bool = false
    @Published private(set) var dismissalReason: LiveActivityDismissalReason?

    private let backend: any LiveActivityBackend
    private let minTelemetryInterval: TimeInterval
    private let now: () -> Date

    private var activity: (any LiveActivityHandle)?
    private var lastSentState: GeotagActivityAttributes.ContentState?
    private var pendingState: GeotagActivityAttributes.ContentState?
    private var lastUpdateAt: Date?
    private var stateObservationTask: Task<Void, Never>?
    private var deferredUpdateTask: Task<Void, Never>?
    private var endingIDs: Set<String> = []
    private var activeEndTasks: [Task<Void, Never>] = []

    init(
        backend: (any LiveActivityBackend)? = nil,
        minTelemetryInterval: TimeInterval = 4.0,
        now: @escaping () -> Date = Date.init
    ) {
        let resolvedBackend = backend ?? SystemLiveActivityBackend()
        self.backend = resolvedBackend
        self.minTelemetryInterval = minTelemetryInterval
        self.now = now
        self.areActivitiesEnabled = resolvedBackend.areActivitiesEnabled
    }

    @discardableResult
    func start(_ state: GeotagActivityAttributes.ContentState) -> Bool {
        refreshAuthorization()
        guard areActivitiesEnabled else {
            syncPublishedRunningState()
            return false
        }

        if let adopted = adoptExistingActivity() {
            activity = adopted
            dismissalReason = nil
            syncPublishedRunningState()
            update(state, force: true)
            return true
        }

        if let current = activity, isHandleLive(current) {
            dismissalReason = nil
            syncPublishedRunningState()
            update(state, force: true)
            return true
        }

        do {
            let created = try backend.request(
                state: state,
                staleDate: staleDate(for: state)
            )
            activity = created
            lastSentState = state
            lastUpdateAt = now()
            dismissalReason = nil
            observeLifecycle(of: created)
            syncPublishedRunningState()
            return true
        } catch {
            print("🔴 Live Activity start failed: \(error)")
            syncPublishedRunningState()
            return false
        }
    }

    @discardableResult
    func restore(_ state: GeotagActivityAttributes.ContentState) -> Bool {
        dismissalReason = nil
        return start(state)
    }

    func dismissByUser() {
        end(reason: .userToggledOff)
    }

    func resetDismissalState() {
        if dismissalReason != nil {
            dismissalReason = nil
        }
    }

    func reconcile(
        shouldBeRunning: Bool,
        allowStart: Bool,
        state: GeotagActivityAttributes.ContentState?,
        force: Bool = false
    ) {
        refreshAuthorization()
        reconcileHandleState(wasExpectedRunning: shouldBeRunning)

        guard shouldBeRunning, let state else {
            if activity != nil || !liveBackendActivities().isEmpty {
                end(reason: nil)
            } else {
                dismissalReason = nil
                syncPublishedRunningState()
            }
            return
        }

        if activity != nil {
            update(state, force: force)
        } else if allowStart, dismissalReason == nil, areActivitiesEnabled {
            _ = start(state)
        } else {
            syncPublishedRunningState()
        }
    }

    func adoptIfRunning(_ state: GeotagActivityAttributes.ContentState) {
        refreshAuthorization()
        guard let adopted = adoptExistingActivity() else {
            syncPublishedRunningState()
            return
        }
        activity = adopted
        dismissalReason = nil
        syncPublishedRunningState()
        update(state, force: true)
    }

    func update(_ state: GeotagActivityAttributes.ContentState, force: Bool = false) {
        if activity == nil {
            activity = adoptExistingActivity()
        }
        guard let activity, isHandleLive(activity), !endingIDs.contains(activity.id) else {
            clearReferences()
            syncPublishedRunningState()
            return
        }

        syncPublishedRunningState()

        if !force, state == lastSentState {
            return
        }

        let currentTime = now()
        let elapsed = lastUpdateAt.map { currentTime.timeIntervalSince($0) } ?? .greatestFiniteMagnitude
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
        end(reason: nil)
    }

    func endSynchronouslyForTermination() {
        let targets = collectTargetsToEnd()
        clearReferences()
        dismissalReason = nil
        syncPublishedRunningState()
        guard !targets.isEmpty else { return }

        let ids = targets.map(\.id)
        endingIDs.formUnion(ids)

        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            for target in targets {
                await target.endImmediately()
            }
            done.signal()
        }
        _ = done.wait(timeout: .now() + .milliseconds(400))
    }

    /// Awaits all in-flight `end()` tasks (primarily for deterministic testing).
    func waitForPendingEnds() async {
        let tasks = activeEndTasks
        for task in tasks {
            await task.value
        }
    }

    // MARK: - Private

    private func end(reason: LiveActivityDismissalReason?) {
        let targets = collectTargetsToEnd()
        clearReferences()
        dismissalReason = reason
        syncPublishedRunningState()

        guard !targets.isEmpty else { return }

        let ids = Set(targets.map(\.id))
        endingIDs.formUnion(ids)

        let endTask = Task { @MainActor [weak self] in
            for target in targets {
                await target.endImmediately()
            }
            self?.endingIDs.subtract(ids)
        }
        activeEndTasks.append(endTask)
    }

    private func collectTargetsToEnd() -> [any LiveActivityHandle] {
        var targets: [any LiveActivityHandle] = []
        var seen: Set<String> = []
        if let current = activity {
            targets.append(current)
            seen.insert(current.id)
        }
        for running in backend.activeActivities() where !seen.contains(running.id) {
            targets.append(running)
            seen.insert(running.id)
        }
        return targets
    }

    private func refreshAuthorization() {
        let enabled = backend.areActivitiesEnabled
        if areActivitiesEnabled != enabled {
            areActivitiesEnabled = enabled
        }
    }

    private func liveBackendActivities() -> [any LiveActivityHandle] {
        backend.activeActivities().filter {
            isHandleLive($0) && !endingIDs.contains($0.id)
        }
    }

    private func reconcileHandleState(wasExpectedRunning: Bool) {
        if let current = activity {
            let liveIDs = Set(liveBackendActivities().map(\.id))
            let stillLive = isHandleLive(current)
                && !endingIDs.contains(current.id)
                && liveIDs.contains(current.id)
            if !stillLive {
                let wasEnding = endingIDs.contains(current.id)
                clearReferences()
                if wasExpectedRunning && !wasEnding && dismissalReason == nil {
                    dismissalReason = .external
                }
            }
        }

        if activity == nil, let adopted = adoptExistingActivity() {
            activity = adopted
            dismissalReason = nil
        }

        syncPublishedRunningState()
    }

    private func adoptExistingActivity() -> (any LiveActivityHandle)? {
        let running = liveBackendActivities()
        guard let primary = running.first else { return nil }
        if running.count > 1 {
            let extras = Array(running.dropFirst())
            let extraIDs = Set(extras.map(\.id))
            endingIDs.formUnion(extraIDs)
            Task { @MainActor [weak self] in
                for duplicate in extras {
                    await duplicate.endImmediately()
                }
                self?.endingIDs.subtract(extraIDs)
            }
        }
        if activity?.id != primary.id {
            observeLifecycle(of: primary)
        }
        return primary
    }

    private func observeLifecycle(of target: any LiveActivityHandle) {
        stateObservationTask?.cancel()
        let targetID = target.id
        let stream = target.stateUpdates()
        stateObservationTask = Task { @MainActor [weak self] in
            for await state in stream {
                guard let self else { break }
                if state == .dismissed || state == .ended {
                    if self.activity?.id == targetID {
                        let endedByUs = self.endingIDs.contains(targetID)
                        self.clearReferences()
                        if !endedByUs && self.dismissalReason == nil {
                            self.dismissalReason = .external
                        }
                        self.syncPublishedRunningState()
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
              isHandleLive(activity),
              !endingIDs.contains(activity.id) else {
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
        to target: any LiveActivityHandle
    ) {
        let targetID = target.id
        lastSentState = state
        lastUpdateAt = now()
        let stale = staleDate(for: state)
        Task { @MainActor [weak self] in
            guard let self, !self.endingIDs.contains(targetID) else { return }
            await target.update(state: state, staleDate: stale)
        }
    }

    private func isHandleLive(_ handle: any LiveActivityHandle) -> Bool {
        handle.currentState == .active || handle.currentState == .stale
    }

    private func syncPublishedRunningState() {
        let running: Bool
        if let current = activity {
            running = isHandleLive(current) && !endingIDs.contains(current.id)
        } else {
            running = false
        }
        if isRunning != running {
            isRunning = running
        }
    }

    private func isHighPriorityChange(
        from old: GeotagActivityAttributes.ContentState?,
        to new: GeotagActivityAttributes.ContentState
    ) -> Bool {
        guard let old else { return true }
        return old.status != new.status
            || old.cameraName != new.cameraName
            || old.modelTitle != new.modelTitle
            || old.placeName != new.placeName
            || old.hasCoordinates != new.hasCoordinates
            || old.stationaryUntil != new.stationaryUntil
    }

    private func staleDate(for state: GeotagActivityAttributes.ContentState) -> Date? {
        switch state.status {
        case .disconnected:
            return (state.lastSync ?? now()).addingTimeInterval(120)
        case .ready:
            return state.gpsStaleDate
        case .gpsUnavailable, .searching, .connecting, .bluetoothOff, .unauthorized, .paused:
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
