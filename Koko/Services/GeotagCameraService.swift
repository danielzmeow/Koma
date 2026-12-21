//
//  GeotagCameraService.swift
//  Koko
//
//  CoreBluetooth central that pairs with a supported camera, runs the
//  brand-specific handshake via a `CameraDriver`, and continuously feeds GPS
//  coordinates so the camera bakes them into EXIF at shutter time.
//
//  Design goals:
//   - Pair once, then auto-connect on every launch with zero taps.
//   - Survive backgrounding via CoreBluetooth state restoration.
//   - Support multiple brands (Fujifilm, Sony, Canon) behind one connection
//     state machine; everything brand-specific lives in the driver.
//

import Combine
import CoreBluetooth
import CoreLocation
import Foundation

/// High-level connection state surfaced to the UI.
enum CameraConnectionState: Equatable {
    case bluetoothOff
    case unauthorized
    case noCamera          // nothing paired yet
    case searching         // looking for the paired camera
    case connecting
    case handshaking
    case ready             // connected & feeding coordinates
    case disconnected      // paired but currently out of range
    case paused            // user switched Koko off; no BLE, no location
}

@MainActor
final class GeotagCameraService: NSObject, ObservableObject {
    // MARK: Observable state

    @Published private(set) var state: CameraConnectionState = .noCamera
    @Published private(set) var pairedCamera: PairedCamera?
    @Published private(set) var discoveredCameras: [DiscoveredCamera] = []
    @Published private(set) var isScanningForPairing = false
    @Published private(set) var lastSyncDate: Date?
    @Published private(set) var lastSentCoordinate: CLLocationCoordinate2D?
    @Published private(set) var syncCount = 0
    /// Master switch: when false, Koko stands fully down (no BLE, no location).
    @Published private(set) var isActive: Bool = PairedCameraStore.backgroundActive

    /// Provider for the latest location, queried lazily when needed.
    var locationProvider: (() -> CLLocation?)?
    /// Log sink (line-oriented), main actor.
    var onLog: ((String) -> Void)?

    // MARK: CoreBluetooth

    private static let restoreIdentifier = "nz.owo.Koko.central"
    private var central: CBCentralManager!
    private(set) var peripheral: CBPeripheral?

    /// Discovered characteristics for the active connection, keyed by UUID.
    private var characteristicsByUUID: [CBUUID: CBCharacteristic] = [:]
    /// Number of services still awaiting characteristic discovery.
    private var pendingServiceDiscoveries = 0

    /// The brand driver for the active connection.
    private var driver: CameraDriver?
    /// Repeating push for cameras that expect periodic coordinate writes.
    private var pushTimer: Timer?

    // MARK: Lifecycle

    /// Create the central. Must run early (app launch) to support state restoration.
    func bootstrap() {
        guard central == nil else { return }
        pairedCamera = PairedCameraStore.load()
        central = CBCentralManager(
            delegate: self,
            queue: nil, // main queue → callbacks arrive on the main actor
            options: [
                CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier,
                CBCentralManagerOptionShowPowerAlertKey: true,
            ]
        )
    }

    // MARK: Pairing

    func startPairingScan() {
        #if DEBUG
        if central?.state != .poweredOn {
            isScanningForPairing = true
            discoveredCameras = Self.debugMockDiscoveredCameras
            log("[Debug] Populated \(discoveredCameras.count) mock cameras for pairing preview")
            return
        }
        #endif
        guard central?.state == .poweredOn else { return }
        discoveredCameras = []
        isScanningForPairing = true
        log("Scanning for cameras to pair…")
        // Cameras advertise different services/manufacturer data; scan broadly
        // and let CameraScanner classify each advertisement.
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false,
        ])
    }

    func stopPairingScan() {
        guard isScanningForPairing else { return }
        isScanningForPairing = false
        if state != .connecting, state != .handshaking, state != .ready {
            central?.stopScan()
        }
    }

    /// Pair with a camera the user picked from the scan results.
    func pair(with discovered: DiscoveredCamera) {
        stopPairingScan()
        central?.stopScan()
        #if DEBUG
        if central?.state != .poweredOn {
            let camera = PairedCamera(
                identifier: discovered.id,
                name: discovered.name,
                brand: discovered.brand,
                fujifilmVariant: discovered.fujifilmVariant,
                token: discovered.token,
                serial: discovered.serial
            )
            pairedCamera = camera
            state = .ready
            lastSyncDate = Date()
            syncCount = max(syncCount, 1)
            log("[Debug] Paired with mock camera \(camera.displayName)")
            return
        }
        #endif
        guard let p = central.retrievePeripherals(withIdentifiers: [discovered.id]).first else {
            log("Could not retrieve peripheral \(discovered.id)")
            return
        }
        let camera = PairedCamera(
            identifier: discovered.id,
            name: discovered.name,
            brand: discovered.brand,
            fujifilmVariant: discovered.fujifilmVariant,
            token: discovered.token,
            serial: discovered.serial
        )
        pairedCamera = camera
        PairedCameraStore.save(camera)
        connect(to: p)
    }

    func forget() {
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        characteristicsByUUID = [:]
        driver = nil
        stopPushTimer()
        pairedCamera = nil
        PairedCameraStore.clear()
        state = .noCamera
        log("Forgot paired camera.")
    }

    // MARK: Auto-connect

    /// Attempt to (re)connect to the paired camera. Idempotent.
    func connectPairedIfNeeded() {
        guard isActive else { state = pairedCamera == nil ? .noCamera : .paused; return }
        guard central?.state == .poweredOn else { return }
        guard let paired = pairedCamera else { state = .noCamera; return }

        // Restored (or already-connected) peripheral: iOS hands it back connected
        // but characteristics aren't persisted, so re-run discovery + handshake.
        if let p = peripheral, p.state == .connected {
            if driver == nil {
                log("Resuming \(paired.displayName) — re-discovering services…")
                p.delegate = self
                state = .handshaking
                p.discoverServices(nil)
            }
            return
        }

        guard peripheral == nil || peripheral?.state == .disconnected else { return }

        if let known = central.retrievePeripherals(withIdentifiers: [paired.identifier]).first {
            log("Auto-connecting to \(paired.displayName)…")
            connect(to: known)
        } else {
            // Not known to the system yet — scan for it, then connect.
            log("Searching for \(paired.displayName)…")
            state = .searching
            central.scanForPeripherals(withServices: nil, options: nil)
        }
    }

    /// Master on/off. When turned off, cancel any connection and stop trying to
    /// reconnect; when turned on, resume auto-connect. Persisted across launches.
    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        PairedCameraStore.backgroundActive = active
        if active {
            log("Koko resumed.")
            connectPairedIfNeeded()
        } else {
            log("Koko paused — standing down (no Bluetooth, no location).")
            central?.stopScan()
            if let peripheral { central?.cancelPeripheralConnection(peripheral) }
            peripheral = nil
            characteristicsByUUID = [:]
            driver = nil
            stopPushTimer()
            state = pairedCamera == nil ? .noCamera : .paused
        }
    }

    private func connect(to p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        characteristicsByUUID = [:]
        driver = nil
        stopPushTimer()
        state = .connecting
        // No timeout: iOS keeps the pending connection and fires when in range.
        central.connect(p, options: [
            CBConnectPeripheralOptionNotifyOnDisconnectionKey: true,
        ])
    }

    // MARK: Geotag push (driven by location updates + timer for push cameras)

    /// Called by AppModel on every fresh location fix.
    func locationUpdated() {
        guard state == .ready else { return }
        driver?.pushGeotag()
    }

    private func startPushTimer() {
        stopPushTimer()
        let interval = TimeInterval(FujifilmProtocol.geotagSyncIntervalSeconds)
        pushTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            // Scheduled on the main run loop, so it fires on the main actor.
            MainActor.assumeIsolated { self?.driver?.pushGeotag() }
        }
    }

    private func stopPushTimer() {
        pushTimer?.invalidate()
        pushTimer = nil
    }

    // MARK: Helpers

    private func log(_ message: String) {
        print("📷 \(message)")
        onLog?(message)
    }
}

// MARK: - DriverHost

extension GeotagCameraService: DriverHost {
    var currentLocation: CLLocation? { locationProvider?() }
    var writesSpeed: Bool { PairedCameraStore.writesSpeed }
    var identityName: String { PairedCameraStore.identityName }

    func characteristic(_ uuid: CBUUID) -> CBCharacteristic? { characteristicsByUUID[uuid] }

    func driverDidBecomeReady() {
        guard state != .ready else { return }
        state = .ready
        log("Ready — feeding GPS to \(pairedCamera?.displayName ?? "camera").")
        if driver?.delivery == .push { startPushTimer() }
        driver?.pushGeotag() // immediate first fix
    }

    func driverDidSendGeotag(_ coordinate: CLLocationCoordinate2D) {
        lastSyncDate = Date()
        lastSentCoordinate = coordinate
        syncCount += 1
        log(String(format: "→ geotag (%.5f, %.5f)", coordinate.latitude, coordinate.longitude))
    }

    func driverLog(_ message: String) { log(message) }
}

// MARK: - CBCentralManagerDelegate

extension GeotagCameraService: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn:
                connectPairedIfNeeded()
            case .poweredOff:
                state = .bluetoothOff
            case .unauthorized:
                state = .unauthorized
            default:
                break
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        willRestoreState dict: [String: Any]
    ) {
        MainActor.assumeIsolated {
            pairedCamera = PairedCameraStore.load()
            if let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
               let p = restored.first {
                log("Restored connection to \(p.name ?? "camera").")
                peripheral = p
                p.delegate = self
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        MainActor.assumeIsolated {
            if isScanningForPairing {
                guard let info = CameraScanner.match(advertisementData: advertisementData,
                                                     peripheral: peripheral, rssi: RSSI) else { return }
                if let idx = discoveredCameras.firstIndex(where: { $0.id == info.id }) {
                    discoveredCameras[idx] = info
                } else {
                    discoveredCameras.append(info)
                    log("Found \(info.displayName) [\(info.brand.displayName)]")
                }
            } else if isActive, let paired = pairedCamera, peripheral.identifier == paired.identifier {
                // Found our paired camera during a fallback scan — connect regardless of brand.
                central.stopScan()
                connect(to: peripheral)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            log("Connected. Discovering services…")
            state = .handshaking
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            log("Failed to connect: \(error?.localizedDescription ?? "unknown")")
            state = .disconnected
            connectPairedIfNeeded()
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            log("Disconnected\(error.map { ": \($0.localizedDescription)" } ?? ".")")
            driver = nil
            stopPushTimer()
            characteristicsByUUID = [:]
            // Paused, or unpaired: stand down and don't re-arm.
            guard isActive, pairedCamera != nil else {
                state = pairedCamera == nil ? .noCamera : .paused
                return
            }
            // Durable reconnect: a no-timeout connect is preserved by the system
            // and fires (waking the app if needed) when the camera reappears —
            // this is what makes walk-stop travel reconnect without any polling.
            central.connect(peripheral, options: [
                CBConnectPeripheralOptionNotifyOnDisconnectionKey: true,
            ])
            state = .searching
        }
    }
}

// MARK: - CBPeripheralDelegate

extension GeotagCameraService: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            guard let services = peripheral.services else { return }
            pendingServiceDiscoveries = services.count
            for service in services {
                peripheral.discoverCharacteristics(nil, for: service)
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            for characteristic in service.characteristics ?? [] {
                characteristicsByUUID[characteristic.uuid] = characteristic
            }
            pendingServiceDiscoveries -= 1
            if pendingServiceDiscoveries <= 0 {
                beginHandshake()
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            driver?.didUpdateValue(for: characteristic.uuid,
                                   bytes: [UInt8](characteristic.value ?? Data()))
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            if let error {
                log("Write failed for \(characteristic.uuid): \(error.localizedDescription)")
            }
            driver?.didWriteValue(for: characteristic.uuid, error: error)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            driver?.didUpdateNotificationState(for: characteristic.uuid, error: error)
        }
    }
}

// MARK: - Handshake bootstrap

private extension GeotagCameraService {
    func beginHandshake() {
        guard let paired = pairedCamera else { return }
        let driver = CameraDriverFactory.make(for: paired, host: self)
        self.driver = driver
        log("Starting \(paired.brand.displayName) handshake…")
        driver.start()
    }
}

#if DEBUG
extension GeotagCameraService {
    static let debugMockDiscoveredCameras: [DiscoveredCamera] = [
        DiscoveredCamera(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555551")!,
            name: "X-E5",
            brand: .fujifilm,
            fujifilmVariant: .secure,
            token: nil,
            serial: Data([0x01, 0x02, 0x03, 0x04, 0x05]),
            rssi: -48
        ),
        DiscoveredCamera(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555552")!,
            name: "ILCE-7M4",
            brand: .sony,
            fujifilmVariant: nil,
            token: nil,
            serial: nil,
            rssi: -67
        ),
        DiscoveredCamera(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555553")!,
            name: "EOS R6 Mark II",
            brand: .canon,
            fujifilmVariant: nil,
            token: nil,
            serial: nil,
            rssi: -88
        ),
    ]

    func applyDebugState(
        state: CameraConnectionState,
        pairedCamera: PairedCamera?,
        lastSyncDate: Date?,
        lastSentCoordinate: CLLocationCoordinate2D?,
        syncCount: Int,
        isActive: Bool
    ) {
        self.state = state
        self.pairedCamera = pairedCamera
        self.lastSyncDate = lastSyncDate
        self.lastSentCoordinate = lastSentCoordinate
        self.syncCount = syncCount
        self.isActive = isActive
    }

    func debugRecordSync(coordinate: CLLocationCoordinate2D) {
        lastSentCoordinate = coordinate
        lastSyncDate = Date()
        syncCount += 1
    }
}
#endif
