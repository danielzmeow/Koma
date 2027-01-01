//
//  GeotagCameraService.swift
//  Koma
//
//  Single persistent CoreBluetooth central for Fujifilm X & GFX bodies.
//  Owns scan/pair/auto-reconnect + CoreBluetooth state restoration, drives
//  pull-based EXIF geotagging via `FujifilmDriver`, AND bridges the live
//  peripheral as a `FujiKit.GATTClient` so Wi-Fi wakeup (`FujiWifiWake`),
//  BLE settings backup (`FujiBLEFlows.backupSettings`), and camera identity
//  queries share one connection-scoped adapter.
//

import Combine
import CoreBluetooth
import CoreLocation
import Foundation
import FujiKit

/// High-level BLE connection state surfaced to the UI.
enum CameraConnectionState: Equatable {
    case bluetoothOff
    case unauthorized
    case noCamera
    case searching
    case connecting
    case handshaking
    case ready
    case disconnected
    case paused
}

@MainActor
final class GeotagCameraService: NSObject, ObservableObject {
    struct GeotagAcknowledgement {
        let fix: CLLocation
        let receivedAt: Date
    }

    // MARK: Observable state

    @Published private(set) var state: CameraConnectionState = .noCamera {
        didSet { if state != .ready { batteryPercent = nil } }
    }
    @Published private(set) var pairedCamera: PairedCamera? {
        didSet {
            if oldValue?.identifier != pairedCamera?.identifier {
                lastAcknowledgedGeotag = nil
                syncCount = 0
            }
        }
    }
    @Published private(set) var discoveredCameras: [DiscoveredCamera] = []
    @Published private(set) var isScanningForPairing = false
    @Published private(set) var lastAcknowledgedGeotag: GeotagAcknowledgement?
    var lastSyncDate: Date? { lastAcknowledgedGeotag?.receivedAt }
    var lastSentCoordinate: CLLocationCoordinate2D? { lastAcknowledgedGeotag?.fix.coordinate }
    @Published private(set) var syncCount = 0
    @Published private(set) var batteryPercent: Int?
    @Published private(set) var firmwareVersion: String?
    @Published private(set) var reportedModel: String?
    /// Master switch: when false, Koma stands fully down (no BLE, no location).
    @Published private(set) var isActive: Bool = PairedCameraStore.backgroundActive

    /// Provider for the latest location, queried lazily when needed.
    var locationProvider: (() -> CLLocation?)?
    /// Invoked whenever the connected camera explicitly requests a geotag fix.
    /// Returns `true` when a fresh cached fix is already available to push right away.
    var onLocationRequested: (() -> Bool)?
    /// Log sink (line-oriented), main actor.
    var onLog: ((String) -> Void)?

    @Published private(set) var isPairing = false
    @Published private(set) var connectionError: String? {
        didSet { isConnectionErrorDismissed = false }
    }
    @Published private(set) var isConnectionErrorDismissed = false
    var requiresManualRetry: Bool {
        state == .disconnected && pairedCamera != nil && connectionError != nil
    }
    @Published private(set) var geotagAvailable = false
    @Published private(set) var shutterAvailable = false
    private(set) var registration: RegisteredCamera?
    private(set) var shutterDriver: FujiShutterDriver?
    var canWakeWifi: Bool { state == .ready && registration != nil }
    var onPaired: (() -> Void)?
    var onShutterDriverChanged: ((FujiShutterDriver?) -> Void)?

    private static let restoreIdentifier = "net.danielz.Koma.central"
    private static let batteryLevel = FujiBLE.normalize("2A19")
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var candidate: PairedCamera?
    private var target: PairedCamera? { candidate ?? pairedCamera }
    private var demo = false
    private var failedAttempts = 0
    private var restored: [CBPeripheral] = []
    private var pendingServices: Set<ObjectIdentifier> = []
    private var characteristics: [String: CBCharacteristic] = [:]
    private var bridge: KomaGATTBridge?
    private var driver: FujifilmDriver?
    private var pendingLocationRequest = false
    private var handshake: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var isAutoRecovering = false
    private var isDiscovering = false
    private var activeConnectStartDelay = 0
    private var didFallbackToImmediateConnect = false
    private var connectionSequence = 0
    private var activeConnectionID = 0
    private var connectRequestedAt: Date?
    private var connectedAt: Date?
    private var registeredAt: Date?
    private var loggedFirstGeotagAck = false

    func bootstrap() {
        guard central == nil else { connectPairedIfNeeded(); return }
        pairedCamera = PairedCameraStore.load()
        central = CBCentralManager(delegate: self, queue: nil, options: [
            CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier,
            CBCentralManagerOptionShowPowerAlertKey: true,
        ])
    }

    // MARK: Pairing

    func startPairingScan() {
        guard !demo, !isPairing else { return }
        discoveredCameras = []
        isScanningForPairing = true
        #if targetEnvironment(simulator) && DEBUG
        if central?.state != .poweredOn {
            discoveredCameras = Self.debugMockDiscoveredCameras
            return
        }
        #endif
        guard central?.state == .poweredOn else { return }
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false,
        ])
    }

    func stopPairingScan() {
        if isScanningForPairing {
            isScanningForPairing = false
            if central?.state == .poweredOn { central.stopScan() }
        }
        if isPairing {
            resetLink("pairing cancelled")
            candidate = nil
            isPairing = false
            state = pairedCamera == nil ? .noCamera : .disconnected
        }
        if peripheral == nil, pairedCamera != nil, connectionError == nil { connectPairedIfNeeded() }
    }

    func pair(with discovered: DiscoveredCamera) {
        guard !demo, !isPairing, isScanningForPairing else { return }
        let camera = PairedCamera(
            identifier: discovered.id, name: discovered.name, fujifilmVariant: discovered.fujifilmVariant,
            token: discovered.token, serial: discovered.serial
        )
        #if targetEnvironment(simulator) && DEBUG
        if central?.state != .poweredOn {
            isScanningForPairing = false
            resetLink("new pairing")
            failedAttempts = 0
            connectionError = nil
            pairedCamera = camera
            state = .ready
            onPaired?()
            return
        }
        #endif
        guard central?.state == .poweredOn,
              let p = central.retrievePeripherals(withIdentifiers: [discovered.id]).first else {
            connectionError = FujiBLEError.notFound.description
            return
        }
        isScanningForPairing = false
        central.stopScan()
        resetLink("new pairing")
        failedAttempts = 0
        candidate = camera
        isPairing = true
        connectionError = nil
        connect(to: p)
    }

    func forget() {
        if demo { return }
        if central?.state == .poweredOn { central.stopScan() }
        isScanningForPairing = false
        resetLink("camera forgotten")
        candidate = nil
        isPairing = false
        pairedCamera = nil
        connectionError = nil
        PairedCameraStore.clear()
        state = .noCamera
        log("Forgot paired camera.")
    }

    func retryConnection() {
        guard !demo, pairedCamera != nil else { return }
        guard state == .disconnected || state == .paused else { return }
        connectionError = nil
        failedAttempts = 0
        if !isActive {
            isActive = true
            PairedCameraStore.backgroundActive = true
            log("BLE active=on (retry)")
        }
        connectPairedIfNeeded()
    }

    func dismissConnectionError() {
        // A terminal BLE failure still needs user action after its details
        // are hidden. Keep the cause until retry, pairing or a state reset.
        if requiresManualRetry {
            isConnectionErrorDismissed = true
        } else {
            connectionError = nil
        }
    }

    func showConnectionErrorDetails() {
        isConnectionErrorDismissed = false
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        guard !demo else {
            state = active ? .ready : .paused
            shutterAvailable = active
            return
        }
        PairedCameraStore.backgroundActive = active
        log("BLE active=\(active ? "on" : "paused")")
        if active {
            failedAttempts = 0
            connectionError = nil
            connectPairedIfNeeded()
        } else {
            if central?.state == .poweredOn { central.stopScan() }
            isScanningForPairing = false
            resetLink("paused")
            candidate = nil
            isPairing = false
            state = pairedCamera == nil ? .noCamera : .paused
        }
    }

    /// Cleanly tears down active scans, pending connections, and GATT sessions
    /// when the user terminates the app, without modifying the persisted
    /// `backgroundActive` preference.
    func shutdownForTermination() {
        guard !demo else { return }
        if central?.state == .poweredOn {
            central.stopScan()
            for p in restored {
                central.cancelPeripheralConnection(p)
            }
        }
        restored.removeAll()
        isScanningForPairing = false
        resetLink("app terminated", disconnect: true)
        candidate = nil
        isPairing = false
        state = pairedCamera == nil ? .noCamera : .disconnected
    }

    // MARK: Single central, one registration per physical connection

    private func resetLink(_ reason: String, disconnect: Bool = true) {
        retry?.cancel()
        retry = nil
        deadline?.cancel()
        deadline = nil
        handshake?.cancel()
        handshake = nil
        isAutoRecovering = false
        isDiscovering = false
        activeConnectStartDelay = 0
        didFallbackToImmediateConnect = false
        activeConnectionID = 0
        connectRequestedAt = nil
        connectedAt = nil
        registeredAt = nil
        loggedFirstGeotagAck = false
        driver?.stop()
        driver = nil
        shutterDriver?.invalidate()
        shutterDriver = nil
        pendingLocationRequest = false
        registration = nil
        geotagAvailable = false
        shutterAvailable = false
        onShutterDriverChanged?(nil)
        bridge?.invalidate(reason)
        bridge = nil
        pendingServices.removeAll()
        characteristics.removeAll()
        reportedModel = nil
        firmwareVersion = nil
        batteryPercent = nil
        let previous = peripheral
        peripheral = nil
        previous?.delegate = nil
        if disconnect, central?.state == .poweredOn, let previous {
            central.cancelPeripheralConnection(previous)
        }
    }

    private func owns(_ p: CBPeripheral) -> Bool {
        !demo && (isActive || isPairing) && peripheral === p && target?.identifier == p.identifier
    }

    private func connectPairedIfNeeded(startDelay: Int = 0) {
        guard !demo, !isScanningForPairing, central?.state == .poweredOn else { return }
        guard let target else { state = .noCamera; return }
        guard isActive || isPairing else { state = .paused; return }
        if let p = peripheral {
            if p.state == .connected, !isDiscovering, bridge == nil, state != .ready { discover(p) }
            if p.state != .disconnected { return }
            let recovering = isAutoRecovering
            resetLink("disconnected", disconnect: false)
            isAutoRecovering = recovering
        }
        if let known = central.retrievePeripherals(withIdentifiers: [target.identifier]).first {
            connect(to: known, startDelay: startDelay)
        } else {
            state = .searching
            if isPairing { armDeadline("finding camera", seconds: 30) }
            // A background scan needs explicit service filters.
            let services = [FujiBLE.reconnectAdvert, FujiBLE.securePairService, FujiBLE.securePairingAdvert,
                            FujiBLE.fileService, FujiBLE.basicPairService]
            central.scanForPeripherals(withServices: services.map { CBUUID(string: $0) }, options: nil)
        }
    }

    private func nextConnectionID() -> Int {
        connectionSequence += 1
        activeConnectionID = connectionSequence
        connectRequestedAt = nil
        connectedAt = nil
        registeredAt = nil
        loggedFirstGeotagAck = false
        return activeConnectionID
    }

    private func connTag(_ id: Int? = nil) -> String {
        let current = id ?? activeConnectionID
        return current > 0 ? "[#\(current)] " : ""
    }

    static func elapsedSecondsString(since start: Date?, now: Date = .now) -> String {
        guard let start else { return "-" }
        return String(format: "%.2fs", max(0, now.timeIntervalSince(start)))
    }

    static func diagnosticErrorSummary(_ error: Error?) -> String {
        guard let error else { return "none" }
        if error is FujiBLEError {
            return String(describing: error)
        }
        let ns = error as NSError
        return "\(ns.domain)#\(ns.code)"
    }

    static func userFacingError(_ error: Error) -> String {
        if let bleError = error as? FujiBLEError {
            return bleError.description
        }
        let ns = error as NSError
        if ns.domain == CBErrorDomain, let code = CBError.Code(rawValue: ns.code) {
            switch code {
            case .connectionTimeout:
                return String(localized: "Camera did not respond in time. Make sure it is turned on and nearby.")
            case .peripheralDisconnected:
                return String(localized: "Camera disconnected unexpectedly.")
            case .peerRemovedPairingInformation:
                return String(localized: "Camera forgot this iPhone. Forget the camera in Settings and pair again.")
            case .encryptionTimedOut:
                return String(localized: "Secure Bluetooth handshake timed out. Check your camera screen and try again.")
            case .unknownDevice:
                return String(localized: "Camera could not be found over Bluetooth. Make sure it is turned on and nearby.")
            case .connectionFailed:
                return String(localized: "Could not connect to the camera. Make sure it is turned on and nearby.")
            case .notConnected:
                return String(localized: "Camera is not connected.")
            default:
                return error.localizedDescription
            }
        }
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
           !description.isEmpty {
            return description
        }
        return error.localizedDescription
    }

    private func connect(to p: CBPeripheral, startDelay: Int = 0) {
        retry?.cancel()
        retry = nil
        isDiscovering = false
        let connID = nextConnectionID()
        connectRequestedAt = .now
        peripheral = p
        p.delegate = self
        if state != .connecting { state = .connecting }
        // Koko keeps an unbounded pending background connection for a saved
        // camera. A user-initiated pairing attempt must be cancellable and finite.
        if isPairing { armDeadline("connecting for pairing", seconds: 45) }
        activeConnectStartDelay = startDelay
        log("\(connTag(connID))BLE connect requested (startDelay=\(startDelay)s, attempts=\(failedAttempts), pairing=\(isPairing))")
        central.connect(p, options: Self.connectOptions(startDelay: startDelay))
    }

    private func armDeadline(_ step: String, seconds: Int) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.failed(FujiBLEError.timeout(step))
        }
    }

    private func discover(_ p: CBPeripheral) {
        guard owns(p), !isDiscovering, bridge == nil, state != .ready else { return }
        isDiscovering = true
        if !isAutoRecovering, state != .handshaking { state = .handshaking }
        armDeadline("discovering camera services", seconds: 30)
        p.discoverServices(nil)
    }

    func failed(_ error: Error, dropped: Bool = false) {
        let stale = FujiBLEFlows.isStaleBond(error)
        let reason: Error = stale ? FujiBLEError.staleBond(target?.name ?? "camera") : error
        let connID = activeConnectionID
        failedAttempts = Self.nextFailureCount(currentAttempts: failedAttempts, registeredAt: registeredAt)
        let pairing = isPairing
        let previousState = state
        let action = Self.recovery(after: reason, state: previousState, dropped: dropped,
                                   pairing: pairing, attempts: failedAttempts)
        let nextDelayDescription: String
        switch action {
        case .reconnect:
            nextDelayDescription = "(\(pairing ? 0 : Self.reconnectDelay(after: failedAttempts))s)"
        case .retry:
            nextDelayDescription = "(\(Self.retryDelay(after: failedAttempts).components.seconds)s)"
        case .stop:
            nextDelayDescription = ""
        }
        log("\(connTag(connID))BLE failure (\(Self.diagnosticErrorSummary(reason)), dropped=\(dropped), prev=\(previousState), attempts=\(failedAttempts)) -> \(action)\(nextDelayDescription)")
        resetLink("connection ended", disconnect: !dropped)
        switch action {
        case .reconnect:
            connectionError = nil
            isAutoRecovering = !pairing && isActive
            let next = Self.stateForRetry(pairing: pairing, active: isActive)
            if state != next { state = next }
            // Submit the durable connection now; bounded backoff is delegated to
            // CoreBluetooth so it continues while the app is suspended.
            connectPairedIfNeeded(startDelay: pairing ? 0 : Self.reconnectDelay(after: failedAttempts))
        case .retry:
            connectionError = nil
            isAutoRecovering = !pairing && isActive
            let next = Self.stateForRetry(pairing: pairing, active: isActive)
            if state != next { state = next }
            let delay = Self.retryDelay(after: failedAttempts)
            retry = Task { [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.retry = nil
                self.connectPairedIfNeeded()
            }
        case .stop:
            isAutoRecovering = false
            connectionError = Self.userFacingError(reason)
            if pairing {
                candidate = nil
                isPairing = false
                state = pairedCamera == nil ? .noCamera : .disconnected
                startPairingScan()
            } else {
                state = pairedCamera == nil ? .noCamera : (isActive ? .disconnected : .paused)
            }
        }
    }

    enum Recovery { case reconnect, retry, stop }

    static let retryDelays: [Duration] = [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(30)]

    static func retryDelay(after attempts: Int) -> Duration {
        let index = min(max(attempts - 1, 0), retryDelays.count - 1)
        return retryDelays[index]
    }

    /// Whole seconds passed to `CBConnectPeripheralOptionStartDelayKey` during
    /// automatic recovery. Start with a 5-second settle window so a camera
    /// switching power states (OFF/ON) is not hit mid-boot by an immediate
    /// encryption handshake, then back off up to 30 seconds.
    static let reconnectDelays: [Int] = [5, 8, 15, 25, 30]

    /// Minimum time a connection must stay registered before a subsequent drop
    /// resets the reconnect backoff sequence back to the first step.
    nonisolated static let stabilityWindow: TimeInterval = 15

    static func nextFailureCount(
        currentAttempts: Int,
        registeredAt: Date?,
        now: Date = .now,
        stabilityWindow: TimeInterval = stabilityWindow
    ) -> Int {
        if let registeredAt, now.timeIntervalSince(registeredAt) >= stabilityWindow {
            return 1
        }
        return currentAttempts + 1
    }

    static func reconnectDelay(after attempts: Int) -> Int {
        let index = min(max(attempts - 1, 0), reconnectDelays.count - 1)
        return reconnectDelays[index]
    }

    static func connectOptions(startDelay: Int) -> [String: Any] {
        var options: [String: Any] = [CBConnectPeripheralOptionNotifyOnDisconnectionKey: true]
        if startDelay > 0 {
            options[CBConnectPeripheralOptionStartDelayKey] = NSNumber(value: startDelay)
        }
        return options
    }

    static func shouldFallbackWithoutStartDelay(
        error: Error, startDelay: Int, pairing: Bool, fallbackUsed: Bool
    ) -> Bool {
        guard !pairing, !fallbackUsed, startDelay > 0 else { return false }
        let ns = error as NSError
        return ns.domain == CBErrorDomain && ns.code == CBError.Code.invalidParameters.rawValue
    }

    /// State shown while a saved camera automatically recovers. Keep the UI in
    /// one busy state instead of flashing away/connecting/handshaking and never
    /// report ready before a fresh registration succeeds.
    static func stateForRetry(pairing: Bool, active: Bool) -> CameraConnectionState {
        if pairing { return .connecting }
        return active ? .connecting : .paused
    }

    static func isTransientLinkError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if FujiBLEFlows.isStaleBond(error) { return false }
        if let error = error as? FujiBLEError {
            switch error {
            case .disconnected, .timeout: return true
            default: return false
            }
        }
        let ns = error as NSError
        guard ns.domain == CBErrorDomain else { return false }
        guard let code = CBError.Code(rawValue: ns.code) else { return false }
        switch code {
        case .connectionTimeout, .encryptionTimedOut, .peripheralDisconnected, .connectionFailed, .notConnected:
            return true
        default:
            return false
        }
    }

    static func recovery(after error: Error, state: CameraConnectionState, dropped: Bool,
                         pairing: Bool, attempts: Int) -> Recovery {
        guard !(error is CancellationError), !FujiBLEFlows.isStaleBond(error) else { return .stop }
        let pairingPending = FujiBLEFlows.isPairingPending(error)
        let transient = isTransientLinkError(error) || pairingPending
        guard transient else { return .stop }
        if pairing {
            // Match FujiKit's three registration attempts, including the expected
            // disconnect after confirming a secure pairing prompt.
            return attempts >= 3 ? .stop : .retry
        }
        // Pairing-pending errors can resolve once, but repeated ones mean the
        // bond is gone; stop instead of retrying authentication forever.
        if pairingPending, attempts >= 3 { return .stop }
        // A saved camera keeps retrying transient failures indefinitely. Every
        // failure submits a durable CoreBluetooth connection immediately; repeated
        // failures use CoreBluetooth's start delay instead of a Swift sleep.
        return .reconnect
    }

    enum RestoredLinkAction: Equatable { case discover, awaitingConnection, reconnect, cancel }

    static func restorationAction(for state: CBPeripheralState, matchesPaired: Bool, active: Bool,
                                  alreadyAdopted: Bool) -> RestoredLinkAction {
        guard matchesPaired, active, !alreadyAdopted else { return .cancel }
        switch state {
        case .connected: return .discover
        case .connecting: return .awaitingConnection
        case .disconnected, .disconnecting: return .reconnect
        @unknown default: return .reconnect
        }
    }

    static func detectShutterCapability(on link: any GATTClient) async -> Bool {
        await link.has(FujiBLE.shutter)
    }

    private func beginHandshake(_ p: CBPeripheral) {
        guard let camera = target, bridge == nil else { return }
        deadline?.cancel()
        let connID = activeConnectionID
        let handshakeStart = Date.now
        log("\(connTag(connID))BLE register start")
        let link = KomaGATTBridge(peripheral: p, table: characteristics) { [weak self] key in
            self?.failed(FujiBLEError.timeout("waiting for \(key)"))
        }
        bridge = link
        characteristics.removeAll()
        handshake = Task { [weak self] in
            do {
                let session = try await RegisteredCamera.register(
                    link, name: PairedCameraStore.identityName, token: camera.token
                )
                guard let self, self.bridge === link, !Task.isCancelled else { return }
                guard link.isLinkUp else {
                    self.failed(FujiBLEError.disconnected("link dropped during registration"))
                    return
                }
                self.log("\(self.connTag(connID))BLE register ok (\(session.variant.rawValue), reg=\(Self.elapsedSecondsString(since: handshakeStart)))")
                let hasShutter = await Self.detectShutterCapability(on: link)
                if session.supportsGeotag {
                    let driver = FujifilmDriver(host: self, link: link)
                    self.driver = driver
                    await driver.configureInterval(for: session.variant)
                    self.log("\(self.connTag(connID))BLE interval configured (+\(Self.elapsedSecondsString(since: handshakeStart)))")
                }
                guard self.bridge === link, !Task.isCancelled else { return }
                guard link.isLinkUp else {
                    self.failed(FujiBLEError.disconnected("link dropped before registration completed"))
                    return
                }
                let shutter = hasShutter ? FujiShutterDriver(link: link) { [weak self] msg in
                    self?.log("\(self?.connTag(connID) ?? "")\(msg)")
                } : nil
                self.didRegister(session, camera: camera, shutterDriver: shutter)
                let info = await FujiBLEFlows.identity(link)
                guard self.bridge === link, !Task.isCancelled else { return }
                self.reportedModel = info["model"]
                self.firmwareVersion = info["firmware"]
                if let value = try? await link.read(Self.batteryLevel), self.bridge === link {
                    self.updateBattery(value)
                }
                let subscribedBattery = await link.subscribe(Self.batteryLevel)
                guard self.bridge === link, !Task.isCancelled else { return }
                let batteryText = self.batteryPercent.map { "\($0)%" } ?? "-"
                self.log("\(self.connTag(connID))BLE post-register done (model=\(info["model"] ?? "-"), fw=\(info["firmware"] ?? "-"), batt=\(batteryText), battSub=\(subscribedBattery), +\(Self.elapsedSecondsString(since: self.registeredAt)))")
            } catch {
                guard let self, self.bridge === link, !Task.isCancelled else { return }
                self.failed(error)
            }
        }
    }

    private func didRegister(
        _ session: RegisteredCamera,
        camera: PairedCamera,
        shutterDriver: FujiShutterDriver?
    ) {
        var confirmed = camera
        confirmed.fujifilmVariant = session.variant
        if session.variant == .secure { confirmed.token = nil }
        let newlyPaired = isPairing
        candidate = nil
        isPairing = false
        connectionError = nil
        if confirmed != pairedCamera {
            PairedCameraStore.save(confirmed)
            pairedCamera = confirmed
        }
        if !isActive {
            shutterDriver?.invalidate()
            resetLink("paired while paused")
            state = .paused
            return
        }
        if newlyPaired { failedAttempts = 0 }
        isAutoRecovering = false
        isDiscovering = false
        retry?.cancel()
        retry = nil
        registration = session
        self.shutterDriver = shutterDriver
        registeredAt = .now
        loggedFirstGeotagAck = false
        lastAcknowledgedGeotag = nil
        pendingLocationRequest = session.supportsGeotag
        if state != .ready { state = .ready }
        geotagAvailable = session.supportsGeotag
        shutterAvailable = shutterDriver != nil
        onShutterDriverChanged?(shutterDriver)
        log("\(connTag())Registered (\(session.variant.rawValue)), GPS \(session.supportsGeotag ? "available" : "unavailable"), Shutter \(shutterDriver != nil ? "available" : "unavailable"), conn=\(Self.elapsedSecondsString(since: connectedAt)).")
        if newlyPaired { onPaired?() }
        locationUpdated()
    }

    private func updateBattery(_ data: Data) {
        if let percent = data.first, percent <= 100 { batteryPercent = Int(percent) }
    }

    func locationUpdated() {
        guard state == .ready, geotagAvailable else { return }
        guard shouldPushCurrentLocation() else { return }
        pushGeotagIfPossible()
    }

    private func shouldPushCurrentLocation(now: Date = .now) -> Bool {
        if pendingLocationRequest || lastSyncDate == nil {
            return true
        }
        guard let current = locationProvider?() else { return false }
        if let lastSyncDate, now.timeIntervalSince(lastSyncDate) >= 15 {
            return true
        }
        if let lastSentCoordinate {
            let previous = CLLocation(latitude: lastSentCoordinate.latitude, longitude: lastSentCoordinate.longitude)
            if current.distance(from: previous) >= 15 {
                return true
            }
        }
        return false
    }

    private func pushGeotagIfPossible() {
        guard state == .ready, geotagAvailable else { return }
        guard let location = locationProvider?(),
              FujifilmDriver.packet(for: location, writesSpeed: writesSpeed) != nil else { return }
        pendingLocationRequest = false
        driver?.pushGeotag()
    }

    private func log(_ message: String) {
        print("📷 \(message)")
        onLog?(message)
    }
}

extension GeotagCameraService: DriverHost {
    var currentLocation: CLLocation? { locationProvider?() }
    var writesSpeed: Bool { PairedCameraStore.writesSpeed }

    func driverDidSendGeotag(_ location: CLLocation) {
        guard state == .ready, geotagAvailable else { return }
        lastAcknowledgedGeotag = GeotagAcknowledgement(fix: location, receivedAt: .now)
        syncCount += 1
        if !loggedFirstGeotagAck {
            loggedFirstGeotagAck = true
            log("\(connTag())Geotag acknowledged (first +\(Self.elapsedSecondsString(since: registeredAt))).")
        } else {
            log("\(connTag())Geotag acknowledged.")
        }
    }

    func driverLog(_ message: String) { log(message) }
}

extension GeotagCameraService: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            guard !demo else { return }
            switch central.state {
            case .poweredOn:
                central.stopScan()
                failedAttempts = 0
                connectionError = nil
                var adoptedRestored = false
                for p in restored {
                    let action = Self.restorationAction(
                        for: p.state,
                        matchesPaired: p.identifier == pairedCamera?.identifier,
                        active: isActive,
                        alreadyAdopted: adoptedRestored || peripheral != nil
                    )
                    switch action {
                    case .discover:
                        adoptedRestored = true
                        let connID = nextConnectionID()
                        connectedAt = .now
                        log("\(connTag(connID))BLE restored (state=connected, action=discover)")
                        peripheral = p
                        p.delegate = self
                        discover(p)
                    case .awaitingConnection:
                        adoptedRestored = true
                        let connID = nextConnectionID()
                        connectRequestedAt = .now
                        log("\(connTag(connID))BLE restored (state=connecting, action=await)")
                        peripheral = p
                        p.delegate = self
                        if state != .connecting { state = .connecting }
                    case .reconnect:
                        adoptedRestored = true
                        log("BLE restored (state=\(p.state.rawValue), action=reconnect)")
                        connect(to: p)
                    case .cancel:
                        central.cancelPeripheralConnection(p)
                    }
                }
                restored.removeAll()
                if isScanningForPairing {
                    startPairingScan()
                } else if !adoptedRestored {
                    connectPairedIfNeeded()
                }
            case .unknown: break
            default:
                resetLink("Bluetooth unavailable", disconnect: false)
                if isPairing {
                    isPairing = false
                    candidate = nil
                    isScanningForPairing = true
                }
                discoveredCameras = []
                state = central.state == .unauthorized ? .unauthorized : .bluetoothOff
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        MainActor.assumeIsolated {
            // CoreBluetooth can deliver restoration before the poweredOn event.
            restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
            if !restored.isEmpty {
                log("BLE willRestoreState (peripherals=\(restored.count))")
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        MainActor.assumeIsolated {
            guard !demo, central.state == .poweredOn else { return }
            if isScanningForPairing {
                guard let info = CameraScanner.match(advertisementData: advertisementData,
                                                     peripheral: peripheral, rssi: RSSI) else { return }
                if let idx = discoveredCameras.firstIndex(where: { $0.id == info.id }) {
                    discoveredCameras[idx] = info
                } else {
                    discoveredCameras.append(info)
                }
            } else if state == .searching, self.peripheral == nil, (isActive || isPairing),
                      peripheral.identifier == target?.identifier {
                central.stopScan()
                connect(to: peripheral)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard owns(peripheral) else { central.cancelPeripheralConnection(peripheral); return }
            connectedAt = .now
            log("\(connTag())BLE connected (wait=\(Self.elapsedSecondsString(since: connectRequestedAt)), startDelay=\(activeConnectStartDelay)s)")
            activeConnectStartDelay = 0
            didFallbackToImmediateConnect = false
            discover(peripheral)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?
    ) {
        MainActor.assumeIsolated {
            guard owns(peripheral) else { return }
            log("\(connTag())BLE didFailToConnect (\(Self.diagnosticErrorSummary(error)), wait=\(Self.elapsedSecondsString(since: connectRequestedAt)), startDelay=\(activeConnectStartDelay)s)")
            let error = error ?? FujiBLEError.disconnected("connect failed")
            if Self.shouldFallbackWithoutStartDelay(
                error: error, startDelay: activeConnectStartDelay,
                pairing: isPairing, fallbackUsed: didFallbackToImmediateConnect
            ) {
                didFallbackToImmediateConnect = true
                log("\(connTag())BLE delayed connect rejected (CBErrorDomain#1); retrying immediately without start delay.")
                connect(to: peripheral)
                return
            }
            failed(error)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
    ) {
        MainActor.assumeIsolated {
            guard owns(peripheral) else { return }
            log("\(connTag())BLE didDisconnect (\(Self.diagnosticErrorSummary(error)), connUptime=\(Self.elapsedSecondsString(since: connectedAt)), regUptime=\(Self.elapsedSecondsString(since: registeredAt)))")
            failed(error ?? FujiBLEError.disconnected("camera disconnected"), dropped: true)
        }
    }
}

extension GeotagCameraService: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        MainActor.assumeIsolated {
            guard owns(peripheral), peripheral.state == .connected else { return }
            let connID = activeConnectionID
            log("\(connTag(connID))BLE didModifyServices (count=\(invalidatedServices.count))")
            resetLink("services changed", disconnect: false)
            activeConnectionID = connID
            connectedAt = .now
            self.peripheral = peripheral
            peripheral.delegate = self
            isAutoRecovering = !isPairing && isActive
            if state != .connecting { state = .connecting }
            discover(peripheral)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard owns(peripheral), isDiscovering, bridge == nil, pendingServices.isEmpty else { return }
            guard error == nil, let services = peripheral.services, !services.isEmpty else {
                failed(error ?? FujiBLEError.unsupported("No camera services found."))
                return
            }
            pendingServices = Set(services.map(ObjectIdentifier.init))
            for service in services { peripheral.discoverCharacteristics(nil, for: service) }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?
    ) {
        MainActor.assumeIsolated {
            guard owns(peripheral), pendingServices.remove(ObjectIdentifier(service)) != nil else { return }
            if let error { failed(error); return }
            for characteristic in service.characteristics ?? [] {
                characteristics[FujiBLE.normalize(characteristic.uuid.uuidString)] = characteristic
            }
            if pendingServices.isEmpty {
                isDiscovering = false
                log("\(connTag())BLE GATT ready (\(characteristics.count) chars, conn=\(Self.elapsedSecondsString(since: connectedAt)))")
                beginHandshake(peripheral)
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?
    ) {
        MainActor.assumeIsolated {
            guard owns(peripheral),
                  let (key, data) = bridge?.didUpdate(characteristic, error: error), state == .ready else { return }
            if key == Self.batteryLevel { updateBattery(data) }
            if key == FujiBLE.locationRequest, data.starts(with: FujifilmProtocol.geotagRequested) {
                pendingLocationRequest = true
                let hasFreshFix = onLocationRequested?() ?? true
                if hasFreshFix {
                    pushGeotagIfPossible()
                }
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?
    ) {
        MainActor.assumeIsolated {
            guard owns(peripheral) else { return }
            bridge?.didWrite(characteristic, error: error)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?
    ) {
        MainActor.assumeIsolated {
            guard owns(peripheral) else { return }
            bridge?.didSubscribe(characteristic, error: error)
        }
    }
}

extension GeotagCameraService {
    func applyDemoState(
        state: CameraConnectionState,
        pairedCamera: PairedCamera?,
        lastAcknowledgedGeotag: GeotagAcknowledgement?,
        syncCount: Int,
        isActive: Bool
    ) {
        demo = state == .ready
        failedAttempts = 0
        if central?.state == .poweredOn { central.stopScan() }
        resetLink("demo mode changed")
        candidate = nil
        isPairing = false
        isScanningForPairing = false
        discoveredCameras = []
        connectionError = nil
        self.state = state
        self.shutterAvailable = demo && isActive
        self.pairedCamera = pairedCamera
        self.lastAcknowledgedGeotag = lastAcknowledgedGeotag
        self.syncCount = syncCount
        self.isActive = isActive
    }
}

#if DEBUG
extension GeotagCameraService {
    static let debugMockDiscoveredCameras: [DiscoveredCamera] = [
        DiscoveredCamera(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555551")!,
            name: "X-E5",
            fujifilmVariant: .secure,
            token: nil,
            serial: Data([0x01, 0x02, 0x03, 0x04, 0x05]),
            rssi: -48
        ),
        DiscoveredCamera(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555552")!,
            name: "X100VI",
            fujifilmVariant: .secure,
            token: nil,
            serial: Data([0x0A, 0x0B, 0x0C, 0x0D, 0x0E]),
            rssi: -59
        ),
        DiscoveredCamera(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555553")!,
            name: "X-T5",
            fujifilmVariant: .basic,
            token: Data([0x12, 0x34, 0x56, 0x78]),
            serial: nil,
            rssi: -73
        ),
    ]
}
#endif
