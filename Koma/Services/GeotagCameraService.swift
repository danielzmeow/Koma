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
    @Published private(set) var connectionError: String?
    @Published private(set) var geotagAvailable = false
    private(set) var registration: RegisteredCamera?
    var canWakeWifi: Bool { state == .ready && registration != nil }
    var onPaired: (() -> Void)?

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

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        guard !demo else { state = active ? .ready : .paused; return }
        PairedCameraStore.backgroundActive = active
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
        deadline?.cancel()
        handshake?.cancel()
        handshake = nil
        driver?.stop()
        driver = nil
        pendingLocationRequest = false
        registration = nil
        geotagAvailable = false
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

    private func connectPairedIfNeeded() {
        guard !demo, !isScanningForPairing, central?.state == .poweredOn else { return }
        guard let target else { state = .noCamera; return }
        guard isActive || isPairing else { state = .paused; return }
        if let p = peripheral {
            if p.state == .connected, state != .handshaking, state != .ready { discover(p) }
            if p.state != .disconnected { return }
            resetLink("disconnected", disconnect: false)
        }
        if let known = central.retrievePeripherals(withIdentifiers: [target.identifier]).first {
            connect(to: known)
        } else {
            state = .searching
            if isPairing { armDeadline("finding camera", seconds: 30) }
            // A background scan needs explicit service filters.
            let services = [FujiBLE.reconnectAdvert, FujiBLE.securePairService, FujiBLE.securePairingAdvert,
                            FujiBLE.fileService, FujiBLE.basicPairService]
            central.scanForPeripherals(withServices: services.map { CBUUID(string: $0) }, options: nil)
        }
    }

    private func connect(to p: CBPeripheral) {
        retry?.cancel()
        peripheral = p
        p.delegate = self
        state = .connecting
        // Koko keeps an unbounded pending background connection for a saved
        // camera. A user-initiated pairing attempt must be cancellable and finite.
        if isPairing { armDeadline("connecting for pairing", seconds: 45) }
        central.connect(p, options: [CBConnectPeripheralOptionNotifyOnDisconnectionKey: true])
    }

    private func armDeadline(_ step: String, seconds: Int) {
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.failed(FujiBLEError.timeout(step))
        }
    }

    private func discover(_ p: CBPeripheral) {
        guard owns(p), state != .handshaking, state != .ready else { return }
        state = .handshaking
        armDeadline("discovering camera services", seconds: 30)
        p.discoverServices(nil)
    }

    private func failed(_ error: Error, dropped: Bool = false) {
        let stale = FujiBLEFlows.isStaleBond(error)
        let reason: Error = stale ? FujiBLEError.staleBond(target?.name ?? "camera") : error
        log("Bluetooth: \(reason)")
        failedAttempts += 1
        let action = Self.recovery(after: reason, state: state, dropped: dropped,
                                   pairing: isPairing, attempts: failedAttempts)
        resetLink("connection ended", disconnect: !dropped)
        state = .disconnected
        switch action {
        case .reconnect:
            // Submit the durable connection while iOS is still delivering the
            // background disconnect event. A delayed Task may be suspended.
            connectPairedIfNeeded()
        case .retry:
            retry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                self?.connectPairedIfNeeded()
            }
        case .stop:
            connectionError = String(describing: reason)
            if isPairing {
                candidate = nil
                isPairing = false
                state = pairedCamera == nil ? .noCamera : .disconnected
                startPairingScan()
            }
        }
    }

    enum Recovery { case reconnect, retry, stop }

    static func recovery(after error: Error, state: CameraConnectionState, dropped: Bool,
                         pairing: Bool, attempts: Int) -> Recovery {
        guard !(error is CancellationError), !FujiBLEFlows.isStaleBond(error) else { return .stop }
        if dropped, state == .ready { return .reconnect }
        // Match FujiKit's three registration attempts, including the expected
        // disconnect after confirming a secure pairing prompt.
        if (pairing || state == .handshaking), attempts >= 3 { return .stop }
        if dropped || FujiBLEFlows.shouldReconnect(after: error, pairingSeen: false) { return .retry }
        if case FujiBLEError.timeout = error { return .retry }
        return .stop
    }

    private func beginHandshake(_ p: CBPeripheral) {
        guard let camera = target, bridge == nil else { return }
        deadline?.cancel()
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
                if session.supportsGeotag {
                    let driver = FujifilmDriver(host: self, link: link)
                    self.driver = driver
                    await driver.configureInterval(for: session.variant)
                }
                guard self.bridge === link, link.isLinkUp, !Task.isCancelled else { return }
                self.didRegister(session, camera: camera)
                let info = await FujiBLEFlows.identity(link)
                guard self.bridge === link, !Task.isCancelled else { return }
                self.reportedModel = info["model"]
                self.firmwareVersion = info["firmware"]
                if let value = try? await link.read(Self.batteryLevel), self.bridge === link {
                    self.updateBattery(value)
                }
                _ = await link.subscribe(Self.batteryLevel)
            } catch {
                guard let self, self.bridge === link, !Task.isCancelled else { return }
                self.failed(error)
            }
        }
    }

    private func didRegister(_ session: RegisteredCamera, camera: PairedCamera) {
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
            resetLink("paired while paused")
            state = .paused
            return
        }
        failedAttempts = 0
        registration = session
        lastAcknowledgedGeotag = nil
        pendingLocationRequest = session.supportsGeotag
        state = .ready
        geotagAvailable = session.supportsGeotag
        log("Registered (\(session.variant.rawValue)), GPS \(session.supportsGeotag ? "available" : "unavailable").")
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
        log("Geotag acknowledged.")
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
                for p in restored {
                    if isActive, p.identifier == pairedCamera?.identifier, peripheral == nil {
                        peripheral = p
                        p.delegate = self
                        state = .connecting
                    } else if p !== peripheral {
                        central.cancelPeripheralConnection(p)
                    }
                }
                restored.removeAll()
                if isScanningForPairing { startPairingScan() } else { connectPairedIfNeeded() }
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
            discover(peripheral)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?
    ) {
        MainActor.assumeIsolated {
            guard owns(peripheral) else { return }
            failed(error ?? FujiBLEError.disconnected("connect failed"), dropped: true)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
    ) {
        MainActor.assumeIsolated {
            guard owns(peripheral) else { return }
            failed(error ?? FujiBLEError.disconnected("camera disconnected"), dropped: true)
        }
    }
}

extension GeotagCameraService: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        MainActor.assumeIsolated {
            guard owns(peripheral), peripheral.state == .connected else { return }
            resetLink("services changed", disconnect: false)
            self.peripheral = peripheral
            peripheral.delegate = self
            state = .connecting
            discover(peripheral)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard owns(peripheral), state == .handshaking, bridge == nil, pendingServices.isEmpty else { return }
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
            if pendingServices.isEmpty { beginHandshake(peripheral) }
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
