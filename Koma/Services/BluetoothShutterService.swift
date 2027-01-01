//
//  BluetoothShutterService.swift
//  Koma
//
//  Fujifilm Bluetooth LE Remote Shutter transport driver and state machine.
//  Reuses Koma's single CoreBluetooth central (`GeotagCameraService`) and
//  per-connection `KomaGATTBridge` (`GATTClient`), strictly serializing every
//  two-write shutter command pair so concurrent ATT writes never collide.
//

import Combine
import Foundation
import FujiKit
import UIKit

/// Fujifilm BLE remote shutter actions on `FujiBLE.shutter` (`7fcf49c6-4ff0-4777-a03d-1a79166af7a8`).
/// Each action consists of two sequential 2-byte Write-With-Response packets: prefix then payload.
enum BluetoothShutterAction: String, Equatable, Sendable {
    case focusPress
    case shutterPress
    case release

    static let prefix = Data([0x01, 0x00])

    var payload: Data {
        switch self {
        case .focusPress: Data([0x03, 0x00])
        case .shutterPress: Data([0x02, 0x00])
        case .release: Data([0x00, 0x00])
        }
    }

    var packets: [Data] {
        [Self.prefix, payload]
    }
}

/// Per-connection shutter transport boundary for testability and strict connection scoping.
@MainActor
protocol BluetoothShutterTransport: AnyObject {
    var isAvailable: Bool { get }
    var hasPendingWrites: Bool { get }
    func enqueue(_ action: BluetoothShutterAction, completion: (@MainActor (Result<Void, Error>) -> Void)?)
    func send(_ action: BluetoothShutterAction) async throws
    func waitForIdle() async
    func invalidate()
}

/// Strict FIFO serialized shutter command queue bound to one BLE connection's `GATTClient`.
/// Guarantees that every 2-write command pair (`[0x01, 0x00]` followed by action bytes)
/// runs atomically without overlapping or triggering `FujiBLEError.busy`, and permanently
/// rejects commands after invalidation so a stale driver can never touch a new connection.
@MainActor
final class FujiShutterDriver: BluetoothShutterTransport {
    private struct QueueEntry {
        let action: BluetoothShutterAction
        let completion: (@MainActor (Result<Void, Error>) -> Void)?
    }

    @MainActor
    private final class SendWaiter {
        private var continuation: CheckedContinuation<Void, Error>?
        private var pendingResult: Result<Void, Error>?
        private var resumed = false

        var isCompleted: Bool { resumed || pendingResult != nil }

        func attach(_ continuation: CheckedContinuation<Void, Error>) {
            if let pendingResult {
                resumed = true
                self.pendingResult = nil
                continuation.resume(with: pendingResult)
                return
            }
            self.continuation = continuation
        }

        func resume(_ result: Result<Void, Error>) {
            guard !resumed else { return }
            if let continuation {
                resumed = true
                self.continuation = nil
                continuation.resume(with: result)
            } else if pendingResult == nil {
                pendingResult = result
            }
        }
    }

    @MainActor
    private final class IdleWaiter {
        private var continuation: CheckedContinuation<Void, Never>?
        private var completed = false

        func attach(_ continuation: CheckedContinuation<Void, Never>) {
            if completed {
                continuation.resume()
                return
            }
            self.continuation = continuation
        }

        func resume() {
            guard !completed else { return }
            completed = true
            let c = continuation
            continuation = nil
            c?.resume()
        }
    }

    private let link: any GATTClient
    private let onLog: (@MainActor (String) -> Void)?
    private var queue: [QueueEntry] = []
    private var inFlightCompletion: (@MainActor (Result<Void, Error>) -> Void)?
    private var idleWaiters: [IdleWaiter] = []
    private var drainTask: Task<Void, Never>?
    private var invalidated = false

    init(link: any GATTClient, log: (@MainActor (String) -> Void)? = nil) {
        self.link = link
        self.onLog = log
    }

    var isAvailable: Bool { !invalidated }
    var hasPendingWrites: Bool { !invalidated && (!queue.isEmpty || drainTask != nil) }

    func enqueue(
        _ action: BluetoothShutterAction,
        completion: (@MainActor (Result<Void, Error>) -> Void)? = nil
    ) {
        guard !invalidated else {
            completion?(.failure(FujiBLEError.disconnected("shutter link closed")))
            return
        }
        queue.append(QueueEntry(action: action, completion: completion))
        startDrainIfNeeded()
    }

    func send(_ action: BluetoothShutterAction) async throws {
        try Task.checkCancellation()
        guard !invalidated else {
            throw FujiBLEError.disconnected("shutter link closed")
        }
        let waiter = SendWaiter()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter.attach(continuation)
                if Task.isCancelled {
                    waiter.resume(.failure(CancellationError()))
                    return
                }
                guard !waiter.isCompleted else { return }
                enqueue(action) { result in
                    waiter.resume(result)
                }
            }
        } onCancel: {
            Task { @MainActor in
                waiter.resume(.failure(CancellationError()))
            }
        }
    }

    func waitForIdle() async {
        guard hasPendingWrites, !Task.isCancelled else { return }
        let waiter = IdleWaiter()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if !hasPendingWrites || Task.isCancelled {
                    waiter.resume()
                    waiter.attach(continuation)
                    return
                }
                idleWaiters.append(waiter)
                waiter.attach(continuation)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                waiter.resume()
                self?.idleWaiters.removeAll { $0 === waiter }
            }
        }
    }

    func invalidate() {
        guard !invalidated else { return }
        invalidated = true
        drainTask?.cancel()
        drainTask = nil
        let activeCompletion = inFlightCompletion
        inFlightCompletion = nil
        let dropped = queue
        queue.removeAll()
        let error = FujiBLEError.disconnected("shutter link invalidated")
        activeCompletion?(.failure(error))
        for entry in dropped {
            entry.completion?(.failure(error))
        }
        resumeIdleWaiters()
    }

    private func startDrainIfNeeded() {
        guard drainTask == nil, !invalidated else { return }
        drainTask = Task { @MainActor [weak self] in
            await self?.drain()
        }
    }

    private func drain() async {
        defer {
            drainTask = nil
            inFlightCompletion = nil
            resumeIdleWaiters()
        }
        while !queue.isEmpty {
            guard !invalidated, !Task.isCancelled else {
                failRemaining(with: FujiBLEError.disconnected("shutter link invalidated"))
                return
            }
            let entry = queue.removeFirst()
            guard await link.isLinkUp, !invalidated else {
                let error = FujiBLEError.disconnected("camera disconnected")
                entry.completion?(.failure(error))
                failRemaining(with: error)
                return
            }
            inFlightCompletion = entry.completion
            do {
                try await link.write(FujiBLE.shutter, BluetoothShutterAction.prefix)
                guard !invalidated, await link.isLinkUp else {
                    throw FujiBLEError.disconnected("camera disconnected mid-command")
                }
                try await link.write(FujiBLE.shutter, entry.action.payload)
                let completion = inFlightCompletion
                inFlightCompletion = nil
                completion?(.success(()))
            } catch {
                onLog?("Shutter \(entry.action.rawValue) failed: \(error)")
                let completion = inFlightCompletion
                inFlightCompletion = nil
                completion?(.failure(error))
                if case FujiBLEError.disconnected = error {
                    failRemaining(with: error)
                    return
                }
            }
        }
    }

    private func failRemaining(with error: Error) {
        let remaining = queue
        queue.removeAll()
        for entry in remaining {
            entry.completion?(.failure(error))
        }
    }

    private func resumeIdleWaiters() {
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

// MARK: - Shutter Modes, Self-Timer & State Machine

enum ShutterMode: String, CaseIterable, Identifiable, Equatable, Sendable {
    case shutter
    case bulb

    var id: String { rawValue }
}

enum ShutterSelfTimer: Int, CaseIterable, Identifiable, Equatable, Sendable {
    case off = 0
    case twoSeconds = 2
    case fiveSeconds = 5
    case tenSeconds = 10

    var id: Int { rawValue }
}

enum BluetoothShutterPhase: Equatable, Sendable {
    case offline
    case idle
    case focusing
    case holdingShutter
    case triggered
    case countingDown(remaining: Int)
    case bulbLocked(elapsed: TimeInterval)
}

@MainActor
final class BluetoothShutterService: ObservableObject {
    typealias Sleep = @MainActor (Duration) async throws -> Void
    typealias Clock = @MainActor () -> Date

    @Published private(set) var phase: BluetoothShutterPhase = .offline
    @Published private(set) var mode: ShutterMode = .shutter
    @Published private(set) var selfTimer: ShutterSelfTimer = .off

    var onLog: ((String) -> Void)?

    private var transport: (any BluetoothShutterTransport)?
    private var isDemoConnected = false
    private var wirePressed = false
    private var shutterTouchID: UUID?
    private var activeShotID: UUID?
    private var focusID: UUID?
    private var bulbID: UUID?
    private var touchDownAt: Date?
    private var isReleasingSingleShot = false

    private var holdPromotionTask: Task<Void, Never>?
    private var singleShotTask: Task<Void, Never>?
    private var triggeredClearTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var bulbStopwatchTask: Task<Void, Never>?
    private var lifecycleObservers: [NSObjectProtocol] = []

    private let now: Clock
    private let sleep: Sleep
    private let holdThreshold: Duration
    private let singleShotPulseDuration: Duration
    private let triggeredDisplayDuration: Duration
    private let stopwatchInterval: Duration

    init(
        now: @escaping Clock = { .now },
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
        holdThreshold: Duration = .milliseconds(240),
        singleShotPulseDuration: Duration = .milliseconds(120),
        triggeredDisplayDuration: Duration = .milliseconds(750),
        stopwatchInterval: Duration = .milliseconds(100),
        observeAppLifecycle: Bool = true
    ) {
        self.now = now
        self.sleep = sleep
        self.holdThreshold = holdThreshold
        self.singleShotPulseDuration = singleShotPulseDuration
        self.triggeredDisplayDuration = triggeredDisplayDuration
        self.stopwatchInterval = stopwatchInterval

        if observeAppLifecycle {
            let center = NotificationCenter.default
            let resign = center.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleAppResignActive()
                }
            }
            let bg = center.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleAppResignActive()
                }
            }
            lifecycleObservers = [resign, bg]
        }
    }

    deinit {
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Derived State

    var isConnected: Bool {
        isDemoConnected || (transport?.isAvailable == true)
    }

    var isBulbLocked: Bool {
        if case .bulbLocked = phase { return true }
        return false
    }

    var isFocusing: Bool { phase == .focusing }
    var isHoldingShutter: Bool { phase == .holdingShutter }
    var isShutterTouchActive: Bool { shutterTouchID != nil }

    var isCountingDown: Bool {
        if case .countingDown = phase { return true }
        return false
    }

    var isBusy: Bool {
        isBulbLocked || isFocusing || isHoldingShutter || isCountingDown
            || shutterTouchID != nil || isReleasingSingleShot
    }

    var canFocus: Bool {
        isConnected && !isBulbLocked && !isCountingDown && !isHoldingShutter
            && shutterTouchID == nil && !isReleasingSingleShot
    }

    var needsWireRelease: Bool {
        isConnected && (wirePressed || (transport?.hasPendingWrites == true))
    }

    // MARK: - Connection & Demo Binding

    func attach(transport: (any BluetoothShutterTransport)?) {
        if transport == nil {
            detachForDisconnect()
            return
        }
        cancelAllTasks()
        wirePressed = false
        shutterTouchID = nil
        activeShotID = nil
        focusID = nil
        bulbID = nil
        touchDownAt = nil
        isReleasingSingleShot = false
        self.transport = transport
        phase = isConnected ? .idle : .offline
    }

    func setDemoConnected(_ connected: Bool) {
        if isDemoConnected == connected {
            if !connected, transport == nil {
                phase = .offline
            } else if connected, phase == .offline {
                phase = .idle
            }
            return
        }
        cancelAllTasks()
        wirePressed = false
        shutterTouchID = nil
        activeShotID = nil
        focusID = nil
        bulbID = nil
        touchDownAt = nil
        isReleasingSingleShot = false
        isDemoConnected = connected
        phase = isConnected ? .idle : .offline
    }

    /// Invoked on BLE disconnect (`resetLink`): cancels all timers and resets state to
    /// offline without attempting any writes on the dead link.
    func detachForDisconnect() {
        cancelAllTasks()
        wirePressed = false
        shutterTouchID = nil
        activeShotID = nil
        focusID = nil
        bulbID = nil
        touchDownAt = nil
        isReleasingSingleShot = false
        transport = nil
        phase = isDemoConnected ? .idle : .offline
    }

    // MARK: - Configuration

    func selectMode(_ newMode: ShutterMode) {
        guard !isBusy, mode != newMode else { return }
        triggeredClearTask?.cancel()
        triggeredClearTask = nil
        if phase == .triggered {
            phase = isConnected ? .idle : .offline
        }
        mode = newMode
    }

    func selectSelfTimer(_ newTimer: ShutterSelfTimer) {
        guard !isBusy else { return }
        triggeredClearTask?.cancel()
        triggeredClearTask = nil
        if phase == .triggered {
            phase = isConnected ? .idle : .offline
        }
        selfTimer = newTimer
    }

    // MARK: - AF Focus (S1 Press-and-Hold)

    @discardableResult
    func beginFocus() -> Bool {
        guard canFocus else { return false }
        triggeredClearTask?.cancel()
        triggeredClearTask = nil
        let id = UUID()
        focusID = id
        phase = .focusing
        wirePressed = true
        enqueuePress(.focusPress) { [weak self] failed in
            guard let self, failed, self.focusID == id else { return }
            self.focusID = nil
            if self.phase == .focusing {
                self.wirePressed = false
                self.phase = self.isConnected ? .idle : .offline
            }
        }
        return true
    }

    func endFocus() {
        guard phase == .focusing else { return }
        focusID = nil
        phase = isConnected ? .idle : .offline
        sendReleaseIfPressed()
    }

    // MARK: - Hero Shutter Control

    /// Press-and-hold entry point for Shutter mode without self-timer:
    /// quick tap (< 240 ms) fires a single shot; hold (>= 240 ms) holds S2 for CL/CH burst until release.
    @discardableResult
    func beginShutterTouch() -> Bool {
        guard isConnected else { return false }
        guard mode == .shutter, selfTimer == .off else { return false }
        guard !isFocusing, !isBulbLocked, !isCountingDown, !isReleasingSingleShot, shutterTouchID == nil else {
            return false
        }

        triggeredClearTask?.cancel()
        triggeredClearTask = nil

        let touchID = UUID()
        shutterTouchID = touchID
        activeShotID = touchID
        touchDownAt = now()
        wirePressed = true

        enqueuePress(.shutterPress) { [weak self] failed in
            guard let self, failed, self.activeShotID == touchID else { return }
            self.holdPromotionTask?.cancel()
            self.holdPromotionTask = nil
            self.singleShotTask?.cancel()
            self.singleShotTask = nil
            self.shutterTouchID = nil
            self.activeShotID = nil
            self.touchDownAt = nil
            self.isReleasingSingleShot = false
            self.wirePressed = false
            self.phase = self.isConnected ? .idle : .offline
        }

        holdPromotionTask?.cancel()
        holdPromotionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.sleep(self.holdThreshold)
            } catch {
                return
            }
            guard !Task.isCancelled, self.shutterTouchID == touchID, self.isConnected else { return }
            self.phase = .holdingShutter
        }
        return true
    }

    func endShutterTouch() {
        guard let touchID = shutterTouchID else { return }
        shutterTouchID = nil
        holdPromotionTask?.cancel()
        holdPromotionTask = nil

        let wasHolding = phase == .holdingShutter
        let downAt = touchDownAt
        touchDownAt = nil

        if wasHolding {
            activeShotID = nil
            sendReleaseIfPressed()
            showTriggeredConfirmation()
            return
        }

        // Quick tap: ensure a short minimum S2 pulse so the camera registers the exposure cleanly.
        let elapsed = downAt.map { max(0, now().timeIntervalSince($0)) } ?? 0
        let pulseSeconds = Self.seconds(from: singleShotPulseDuration)
        let remaining = max(0, pulseSeconds - elapsed)

        let remainingMillis = Int((remaining * 1000).rounded())
        if remainingMillis <= 0 {
            activeShotID = nil
            sendReleaseIfPressed()
            showTriggeredConfirmation()
            return
        }

        isReleasingSingleShot = true
        singleShotTask?.cancel()
        singleShotTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.singleShotTask != nil {
                    self.singleShotTask = nil
                }
            }
            do {
                try await self.sleep(.milliseconds(remainingMillis))
            } catch {
                self.isReleasingSingleShot = false
                if self.activeShotID == touchID {
                    self.activeShotID = nil
                }
                return
            }
            self.isReleasingSingleShot = false
            guard !Task.isCancelled, self.isConnected, self.activeShotID == touchID else { return }
            self.activeShotID = nil
            self.sendReleaseIfPressed()
            self.showTriggeredConfirmation()
        }
    }

    /// Tap entry point for Bulb mode, self-timer mode, and VoiceOver single-shot action.
    func handleShutterTap() {
        guard isConnected else { return }

        if isCountingDown {
            cancelCountdown()
            return
        }

        if isBulbLocked {
            stopBulb()
            return
        }

        guard !isFocusing, !isHoldingShutter, shutterTouchID == nil, !isReleasingSingleShot else { return }

        if selfTimer != .off {
            startCountdown()
            return
        }

        switch mode {
        case .shutter:
            fireSingleShot()
        case .bulb:
            startBulb()
        }
    }

    /// Fires a single complete S2 pulse (`shutterPress` -> brief pulse -> `release`).
    func fireSingleShot() {
        guard isConnected else { return }
        guard !isFocusing, !isHoldingShutter, !isBulbLocked, !isCountingDown,
              shutterTouchID == nil, !isReleasingSingleShot else { return }
        fireSingleShotInternal()
    }

    private func fireSingleShotInternal() {
        triggeredClearTask?.cancel()
        triggeredClearTask = nil
        isReleasingSingleShot = true
        wirePressed = true

        singleShotTask?.cancel()
        singleShotTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isReleasingSingleShot = false
                self.singleShotTask = nil
            }
            do {
                try await self.sendWire(.shutterPress)
                guard !Task.isCancelled, self.isConnected else { return }
                self.phase = .triggered
                try await self.sleep(self.singleShotPulseDuration)
                guard !Task.isCancelled, self.isConnected else { return }
                self.wirePressed = false
                try await self.sendWire(.release)
                guard !Task.isCancelled, self.isConnected else { return }
                self.showTriggeredConfirmation()
            } catch is CancellationError {
                return
            } catch {
                self.wirePressed = false
                self.phase = self.isConnected ? .idle : .offline
            }
        }
    }

    // MARK: - Self-Timer Countdown

    func startCountdown() {
        guard isConnected, selfTimer != .off else { return }
        guard !isBusy else { return }

        triggeredClearTask?.cancel()
        triggeredClearTask = nil

        let totalSeconds = selfTimer.rawValue
        phase = .countingDown(remaining: totalSeconds)

        countdownTask?.cancel()
        countdownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.countdownTask = nil }
            var remaining = totalSeconds
            while remaining > 0 {
                do {
                    try await self.sleep(.seconds(1))
                } catch {
                    return
                }
                guard !Task.isCancelled, self.isConnected else { return }
                remaining -= 1
                if remaining > 0 {
                    self.phase = .countingDown(remaining: remaining)
                }
            }
            guard !Task.isCancelled, self.isConnected else { return }
            self.countdownTask = nil
            switch self.mode {
            case .shutter:
                self.fireSingleShotInternal()
            case .bulb:
                self.beginBulbLock()
            }
        }
    }

    func cancelCountdown() {
        guard isCountingDown, countdownTask != nil else { return }
        countdownTask?.cancel()
        countdownTask = nil
        phase = isConnected ? .idle : .offline
    }

    // MARK: - Bulb Lock & Stopwatch

    func startBulb() {
        guard isConnected else { return }
        guard !isBusy else { return }
        beginBulbLock()
    }

    private func beginBulbLock() {
        triggeredClearTask?.cancel()
        triggeredClearTask = nil

        let startedAt = now()
        let id = UUID()
        bulbID = id
        wirePressed = true
        phase = .bulbLocked(elapsed: 0)

        enqueuePress(.shutterPress) { [weak self] failed in
            guard let self, failed, self.bulbID == id, self.isBulbLocked else { return }
            self.bulbStopwatchTask?.cancel()
            self.bulbStopwatchTask = nil
            self.bulbID = nil
            self.wirePressed = false
            self.phase = self.isConnected ? .idle : .offline
        }

        bulbStopwatchTask?.cancel()
        bulbStopwatchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.bulbStopwatchTask = nil }
            while !Task.isCancelled {
                do {
                    try await self.sleep(self.stopwatchInterval)
                } catch {
                    return
                }
                guard !Task.isCancelled, self.isBulbLocked, self.isConnected else { return }
                let elapsed = max(0, self.now().timeIntervalSince(startedAt))
                self.phase = .bulbLocked(elapsed: elapsed)
            }
        }
    }

    func stopBulb() {
        guard isBulbLocked else { return }
        bulbID = nil
        bulbStopwatchTask?.cancel()
        bulbStopwatchTask = nil
        phase = isConnected ? .idle : .offline
        sendReleaseIfPressed()
    }

    // MARK: - Safety & Lifecycle Guards

    /// Called when the Remote Shutter sheet disappears.
    func handleSheetDisappear() {
        safeReleaseOnInterrupt(reason: "sheet dismissed")
    }

    /// Called when the app resigns active or enters background.
    func handleAppResignActive() {
        safeReleaseOnInterrupt(reason: "app resigned active")
    }

    /// Cancels any pending countdown/UI timers immediately without writing to BLE.
    func cancelPendingTimers() {
        countdownTask?.cancel()
        countdownTask = nil
        holdPromotionTask?.cancel()
        holdPromotionTask = nil
        triggeredClearTask?.cancel()
        triggeredClearTask = nil
        if isCountingDown || phase == .triggered {
            phase = isConnected ? .idle : .offline
        }
    }

    /// Sends Release (if pressed/locked and link is up) or waits for any already-queued
    /// shutter writes to finish draining, up to `timeout`, before handing the BLE link
    /// over to Wi-Fi wake, settings backup, pause, or forget.
    func releaseAndReset(timeout: Duration = .milliseconds(600)) async {
        cancelAllTasks()
        shutterTouchID = nil
        activeShotID = nil
        focusID = nil
        bulbID = nil
        touchDownAt = nil
        isReleasingSingleShot = false

        let shouldWriteRelease = wirePressed && isConnected
        let shouldWaitForQueue = !shouldWriteRelease && isConnected && (transport?.hasPendingWrites == true)
        wirePressed = false
        phase = isConnected ? .idle : .offline

        guard shouldWriteRelease || shouldWaitForQueue else { return }
        if isDemoConnected, transport == nil {
            if shouldWriteRelease {
                onLog?("[Demo] Shutter release")
            }
            return
        }
        guard let transport, transport.isAvailable else { return }

        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                if shouldWriteRelease {
                    _ = try? await transport.send(.release)
                } else {
                    await transport.waitForIdle()
                }
            }
            group.addTask { @MainActor [sleep] in
                try? await sleep(timeout)
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// Best-effort synchronous enqueue of Release for teardown/interrupt paths.
    func safeReleaseOnInterrupt(reason: String) {
        let hadWork = wirePressed || isBusy || phase == .triggered
        cancelAllTasks()
        shutterTouchID = nil
        activeShotID = nil
        focusID = nil
        bulbID = nil
        touchDownAt = nil
        isReleasingSingleShot = false

        let shouldWriteRelease = wirePressed && isConnected
        wirePressed = false
        phase = isConnected ? .idle : .offline

        guard shouldWriteRelease else { return }
        onLog?("Shutter auto-release (\(reason))")
        if isDemoConnected, transport == nil {
            onLog?("[Demo] Shutter release")
            return
        }
        transport?.enqueue(.release, completion: nil)
        _ = hadWork
    }

    // MARK: - Formatting

    static func formatBulbElapsed(_ elapsed: TimeInterval) -> String {
        let clamped = max(0, elapsed)
        let totalTenths = Int((clamped * 10).rounded(.down))
        let tenths = totalTenths % 10
        let totalSeconds = totalTenths / 10
        let seconds = totalSeconds % 60
        let minutes = totalSeconds / 60
        return String(format: "%02d:%02d.%d", minutes, seconds, tenths)
    }

    // MARK: - Private Helpers

    private func showTriggeredConfirmation() {
        guard isConnected else {
            phase = .offline
            return
        }
        phase = .triggered
        triggeredClearTask?.cancel()
        triggeredClearTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.triggeredClearTask = nil }
            do {
                try await self.sleep(self.triggeredDisplayDuration)
            } catch {
                return
            }
            guard !Task.isCancelled, self.phase == .triggered else { return }
            self.phase = self.isConnected ? .idle : .offline
        }
    }

    private func enqueuePress(
        _ action: BluetoothShutterAction,
        onComplete: @escaping @MainActor (Bool) -> Void
    ) {
        if isDemoConnected, transport == nil {
            onLog?("[Demo] Shutter \(action.rawValue)")
            onComplete(false)
            return
        }
        guard let transport, transport.isAvailable else {
            onComplete(true)
            return
        }
        transport.enqueue(action) { result in
            switch result {
            case .success:
                onComplete(false)
            case .failure:
                onComplete(true)
            }
        }
    }

    private func sendReleaseIfPressed() {
        guard wirePressed else { return }
        wirePressed = false
        guard isConnected else { return }
        if isDemoConnected, transport == nil {
            onLog?("[Demo] Shutter release")
            return
        }
        transport?.enqueue(.release, completion: nil)
    }

    private func sendWire(_ action: BluetoothShutterAction) async throws {
        if isDemoConnected, transport == nil {
            onLog?("[Demo] Shutter \(action.rawValue)")
            return
        }
        guard let transport, transport.isAvailable else {
            throw FujiBLEError.disconnected("camera offline")
        }
        try await transport.send(action)
    }

    private func cancelAllTasks() {
        holdPromotionTask?.cancel()
        holdPromotionTask = nil
        singleShotTask?.cancel()
        singleShotTask = nil
        triggeredClearTask?.cancel()
        triggeredClearTask = nil
        countdownTask?.cancel()
        countdownTask = nil
        bulbStopwatchTask?.cancel()
        bulbStopwatchTask = nil
    }

    private static func seconds(from duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}
