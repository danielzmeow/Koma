import Foundation
import Testing
@testable import Koma

@MainActor
private final class FakeLiveActivityHandle: LiveActivityHandle {
    let id: String
    var currentState: LiveActivityLifecycleState = .active
    var updatedStates: [GeotagActivityAttributes.ContentState] = []
    var endCallCount = 0
    var suspendEndGate: CheckedContinuation<Void, Never>?
    var shouldSuspendOnEnd = false

    private var stateContinuation: AsyncStream<LiveActivityLifecycleState>.Continuation?

    init(id: String) {
        self.id = id
    }

    func update(state: GeotagActivityAttributes.ContentState, staleDate: Date?) async {
        updatedStates.append(state)
    }

    func endImmediately() async {
        endCallCount += 1
        if shouldSuspendOnEnd {
            await withCheckedContinuation { continuation in
                suspendEndGate = continuation
            }
        }
        currentState = .ended
        stateContinuation?.yield(.ended)
        stateContinuation?.finish()
    }

    func releaseEnd() {
        shouldSuspendOnEnd = false
        suspendEndGate?.resume()
        suspendEndGate = nil
    }

    func simulateExternalDismissal() {
        currentState = .dismissed
        stateContinuation?.yield(.dismissed)
        stateContinuation?.finish()
    }

    func stateUpdates() -> AsyncStream<LiveActivityLifecycleState> {
        AsyncStream { continuation in
            self.stateContinuation = continuation
        }
    }
}

@MainActor
private final class FakeLiveActivityBackend: LiveActivityBackend {
    var areActivitiesEnabled: Bool = true
    var handles: [FakeLiveActivityHandle] = []
    var requestCount = 0
    var shouldFailRequests = false

    struct RequestError: Error {}

    func activeActivities() -> [any LiveActivityHandle] {
        handles.filter { $0.currentState == .active || $0.currentState == .stale }
    }

    func request(
        state: GeotagActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> any LiveActivityHandle {
        requestCount += 1
        if shouldFailRequests {
            throw RequestError()
        }
        let handle = FakeLiveActivityHandle(id: "la-\(requestCount)")
        handles.append(handle)
        return handle
    }
}

@MainActor
struct LiveActivityLifecycleTests {
    private let taggingState = GeotagActivityAttributes.ContentState(
        cameraName: "FUJIFILM X-E5",
        modelTitle: "X-E5",
        status: .ready,
        latitude: 31.20583,
        longitude: 121.44612,
        altitude: 14.2,
        horizontalAccuracy: 5.0,
        placeName: "Hengshan Rd 880, Xuhui",
        lastSync: Date(timeIntervalSince1970: 1_000),
        fixTimestamp: Date(timeIntervalSince1970: 999),
        syncCount: 42
    )

    private let pausedState = GeotagActivityAttributes.ContentState(
        cameraName: "FUJIFILM X-E5",
        modelTitle: "X-E5",
        status: .paused
    )

    @Test func pauseImmediatelyEndsActivityAndBlocksRacingUpdates() async {
        let backend = FakeLiveActivityBackend()
        let controller = LiveActivityController(backend: backend)

        #expect(controller.start(taggingState))
        #expect(controller.isRunning)
        let handle = backend.handles[0]
        handle.shouldSuspendOnEnd = true

        // Pause ends the Live Activity, even before the async end() finishes.
        controller.reconcile(shouldBeRunning: false, allowStart: true, state: pausedState, force: true)
        #expect(!controller.isRunning)

        // Let the end task enter `endImmediately()` and suspend on the gate.
        await Task.yield()

        // A racing update (e.g. from camera.objectWillChange) must not re-adopt or update the dying activity.
        controller.update(pausedState, force: true)
        #expect(!controller.isRunning)

        handle.releaseEnd()
        await controller.waitForPendingEnds()

        #expect(handle.endCallCount == 1)
        #expect(handle.updatedStates.isEmpty)
        #expect(handle.currentState == .ended)
    }

    @Test func appearsWhenForegroundReconcilesDuringActiveGeotagging() async {
        let backend = FakeLiveActivityBackend()
        let controller = LiveActivityController(backend: backend)

        // Background boot cannot start a new Live Activity.
        controller.reconcile(shouldBeRunning: true, allowStart: false, state: taggingState, force: true)
        #expect(!controller.isRunning)
        #expect(backend.requestCount == 0)

        // Once foreground becomes active while geotagging is on, it starts automatically.
        controller.reconcile(shouldBeRunning: true, allowStart: true, state: taggingState, force: true)
        #expect(controller.isRunning)
        #expect(backend.requestCount == 1)
    }

    @Test func externallyDismissedActivityCanBeRestoredWhileTaggingStaysOn() async {
        let backend = FakeLiveActivityBackend()
        let controller = LiveActivityController(backend: backend)

        #expect(controller.start(taggingState))
        let firstHandle = backend.handles[0]

        // User accidentally swipes away the Live Activity on the Lock Screen.
        firstHandle.simulateExternalDismissal()
        // Reconcile on returning to foreground detects the dismissal.
        controller.reconcile(shouldBeRunning: true, allowStart: true, state: taggingState, force: true)

        #expect(!controller.isRunning)
        #expect(controller.dismissalReason == .external)
        #expect(backend.requestCount == 1)

        // User taps Restore / toggles Live Activity back on while tagging is still active.
        #expect(controller.restore(taggingState))
        #expect(controller.isRunning)
        #expect(controller.dismissalReason == nil)
        #expect(backend.requestCount == 2)
    }

    @Test func userToggleOffAndPauseResumeResetWorkCleanly() async {
        let backend = FakeLiveActivityBackend()
        let controller = LiveActivityController(backend: backend)

        #expect(controller.start(taggingState))
        controller.dismissByUser()
        await controller.waitForPendingEnds()

        #expect(!controller.isRunning)
        #expect(controller.dismissalReason == .userToggledOff)

        // Subsequent foreground reconciles respect the explicit opt-out.
        controller.reconcile(shouldBeRunning: true, allowStart: true, state: taggingState, force: true)
        #expect(!controller.isRunning)
        #expect(backend.requestCount == 1)

        // Pausing and resuming Koma starts a fresh session.
        controller.resetDismissalState()
        controller.reconcile(shouldBeRunning: true, allowStart: true, state: taggingState, force: true)
        #expect(controller.isRunning)
        #expect(backend.requestCount == 2)
    }

    @Test func pausedLaunchCleansUpOrphanedLiveActivity() async {
        let backend = FakeLiveActivityBackend()
        let orphan = FakeLiveActivityHandle(id: "orphan-1")
        backend.handles = [orphan]
        let controller = LiveActivityController(backend: backend)

        controller.reconcile(shouldBeRunning: false, allowStart: false, state: pausedState, force: true)
        await controller.waitForPendingEnds()

        #expect(!controller.isRunning)
        #expect(orphan.endCallCount == 1)
        #expect(orphan.currentState == .ended)
    }
}
