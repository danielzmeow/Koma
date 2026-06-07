//
//  FujifilmCameraService.swift
//  Koko
//
//  CoreBluetooth central that pairs with a Fujifilm camera, performs the
//  Secure (or Basic) handshake, and continuously feeds GPS coordinates so the
//  camera bakes them into EXIF at shutter time.
//
//  Design goals:
//   - Pair once, then auto-connect on every launch with zero taps.
//   - Survive backgrounding via CoreBluetooth state restoration.
//   - Support both the Secure (modern, bonded) and Basic (token) dialects.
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
}

/// A camera discovered during pairing scan.
struct DiscoveredCamera: Identifiable, Equatable {
    let id: UUID
    let name: String
    let variant: CameraVariant
    let token: Data?
    let serial: Data?
    let rssi: Int
}

@MainActor
final class FujifilmCameraService: NSObject, ObservableObject {
    // MARK: Observable state

    @Published private(set) var state: CameraConnectionState = .noCamera
    @Published private(set) var pairedCamera: PairedCamera?
    @Published private(set) var discoveredCameras: [DiscoveredCamera] = []
    @Published private(set) var isScanningForPairing = false
    @Published private(set) var lastSyncDate: Date?
    @Published private(set) var lastSentCoordinate: CLLocationCoordinate2D?
    @Published private(set) var syncCount = 0

    /// Provider for the latest location, queried lazily when the camera asks.
    var locationProvider: (() -> CLLocation?)?
    /// Log sink (line-oriented), main actor.
    var onLog: ((String) -> Void)?

    // MARK: CoreBluetooth

    private static let restoreIdentifier = "nz.owo.Koko.central"
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?

    /// Discovered characteristics for the active connection, keyed by UUID.
    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    /// Number of services still awaiting characteristic discovery.
    private var pendingServiceDiscoveries = 0
    /// Whether the current connection is a brand-new pairing (vs. a reconnect).
    private var isPairingFlow = false
    private var handshakeComplete = false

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
        guard central?.state == .poweredOn else { return }
        discoveredCameras = []
        isScanningForPairing = true
        log("Scanning for cameras to pair…")
        // Fuji advertises its services + manufacturer data; scan broadly and
        // filter on the 0x04D8 company id in didDiscover.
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
        guard let p = central.retrievePeripherals(withIdentifiers: [discovered.id]).first else {
            log("Could not retrieve peripheral \(discovered.id)")
            return
        }
        let camera = PairedCamera(
            identifier: discovered.id,
            name: discovered.name,
            variant: discovered.variant,
            token: discovered.token,
            serial: discovered.serial
        )
        pairedCamera = camera
        PairedCameraStore.save(camera)
        isPairingFlow = true
        connect(to: p)
    }

    func forget() {
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        characteristics = [:]
        pairedCamera = nil
        handshakeComplete = false
        PairedCameraStore.clear()
        state = .noCamera
        log("Forgot paired camera.")
    }

    // MARK: Auto-connect

    /// Attempt to (re)connect to the paired camera. Idempotent.
    func connectPairedIfNeeded() {
        guard central?.state == .poweredOn else { return }
        guard let paired = pairedCamera else { state = .noCamera; return }

        // Restored (or already-connected) peripheral: iOS hands it back connected
        // but characteristics aren't persisted, so re-run discovery + handshake.
        if let p = peripheral, p.state == .connected {
            if !handshakeComplete {
                log("Resuming \(paired.name) — re-discovering services…")
                p.delegate = self
                state = .handshaking
                p.discoverServices(nil)
            }
            return
        }

        guard peripheral == nil || peripheral?.state == .disconnected else { return }

        if let known = central.retrievePeripherals(withIdentifiers: [paired.identifier]).first {
            log("Auto-connecting to \(paired.name)…")
            isPairingFlow = false
            connect(to: known)
        } else {
            // Not known to the system yet — scan for it, then connect.
            log("Searching for \(paired.name)…")
            state = .searching
            central.scanForPeripherals(withServices: nil, options: nil)
        }
    }

    private func connect(to p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        characteristics = [:]
        handshakeComplete = false
        state = .connecting
        // No timeout: iOS keeps the pending connection and fires when in range.
        central.connect(p, options: [
            CBConnectPeripheralOptionNotifyOnDisconnectionKey: true,
        ])
    }

    // MARK: Geotag delivery

    private func sendGeotag() {
        guard let characteristic = characteristics[FujifilmProtocol.Shared.geotagCharacteristic],
              let location = locationProvider?() else { return }

        let speed = PairedCameraStore.writesSpeed ? max(location.speed, 0) : nil
        let packet = FujifilmProtocol.geotagPacket(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            altitude: location.altitude,
            date: Date(),
            speed: speed
        )
        peripheral?.writeValue(packet, for: characteristic, type: .withResponse)
        lastSyncDate = Date()
        lastSentCoordinate = location.coordinate
        syncCount += 1
        log(String(format: "→ geotag (%.5f, %.5f)",
                   location.coordinate.latitude, location.coordinate.longitude))
    }

    // MARK: Helpers

    private func log(_ message: String) {
        print("📷 \(message)")
        onLog?(message)
    }
}

// MARK: - CBCentralManagerDelegate

extension FujifilmCameraService: CBCentralManagerDelegate {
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
                isPairingFlow = false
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
            guard let info = Self.parseFujifilm(advertisementData: advertisementData,
                                                peripheral: peripheral, rssi: RSSI) else { return }

            if isScanningForPairing {
                if let idx = discoveredCameras.firstIndex(where: { $0.id == info.id }) {
                    discoveredCameras[idx] = info
                } else {
                    discoveredCameras.append(info)
                    log("Found \(info.name) [\(info.variant.rawValue)]")
                }
            } else if let paired = pairedCamera, info.id == paired.identifier {
                // Found our paired camera during a fallback scan.
                central.stopScan()
                isPairingFlow = false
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
            // Re-arm a pending connection so it reconnects when back in range.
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
            handshakeComplete = false
            characteristics = [:]
            state = pairedCamera == nil ? .noCamera : .disconnected
            // Durable reconnect: ask iOS to reconnect when the camera reappears.
            if pairedCamera != nil {
                central.connect(peripheral, options: [
                    CBConnectPeripheralOptionNotifyOnDisconnectionKey: true,
                ])
                state = .searching
            }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension FujifilmCameraService: CBPeripheralDelegate {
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
                characteristics[characteristic.uuid] = characteristic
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
            let bytes = [UInt8](characteristic.value ?? Data())
            switch characteristic.uuid {
            case FujifilmProtocol.Secure.statusCharacteristic:
                handleStatusRead(bytes)
            case FujifilmProtocol.Shared.geotagUpdate:
                if bytes.starts(with: FujifilmProtocol.Signal.geotagRequested) {
                    // The camera asking us for coordinates is definitive proof
                    // the link is live, so promote to .ready even if the
                    // subscription-confirmation callback never drove us there.
                    markReady()
                    sendGeotag()
                }
            case FujifilmProtocol.Shared.notify1:
                if bytes.starts(with: FujifilmProtocol.Signal.configured) {
                    log("Camera reports configured.")
                }
            default:
                break
            }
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
                return
            }
            advanceHandshake(after: characteristic.uuid)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            advanceHandshake(afterSubscribing: characteristic.uuid)
        }
    }
}

// MARK: - Handshake state machine

private extension FujifilmCameraService {
    func characteristic(_ uuid: CBUUID) -> CBCharacteristic? { characteristics[uuid] }

    func beginHandshake() {
        guard let variant = pairedCamera?.variant else { return }
        log("Beginning \(variant.rawValue) handshake…")
        switch variant {
        case .secure:
            // Reading the (encrypted) status characteristic triggers iOS bonding.
            if let status = characteristic(FujifilmProtocol.Secure.statusCharacteristic) {
                peripheral?.readValue(for: status)
            } else {
                log("Status characteristic missing; subscribing directly.")
                subscribeNotificationsThenReady()
            }
        case .basic:
            // Write the 4-byte pairing token, then identify.
            if let token = pairedCamera?.token,
               let pairChar = characteristic(FujifilmProtocol.Shared.pairTokenCharacteristic) {
                peripheral?.writeValue(token, for: pairChar, type: .withResponse)
            } else {
                writeIdentity()
            }
        }
    }

    func handleStatusRead(_ bytes: [UInt8]) {
        guard bytes.count >= 3,
              let status = characteristic(FujifilmProtocol.Secure.statusCharacteristic) else {
            subscribeNotificationsThenReady()
            return
        }
        // Echo first three bytes, set the ack flag byte to 0x20.
        let ack = Data([bytes[0], bytes[1], bytes[2], 0x20])
        peripheral?.writeValue(ack, for: status, type: .withResponse)
    }

    func writeIdentity() {
        guard let identity = characteristic(FujifilmProtocol.Shared.identityCharacteristic) else {
            subscribeNotificationsThenReady()
            return
        }
        let name = Data(PairedCameraStore.identityName.utf8)
        peripheral?.writeValue(name, for: identity, type: .withResponse)
    }

    /// Drive the handshake forward after a `.withResponse` write completes.
    func advanceHandshake(after uuid: CBUUID) {
        switch uuid {
        case FujifilmProtocol.Secure.statusCharacteristic,
             FujifilmProtocol.Shared.pairTokenCharacteristic:
            writeIdentity()
        case FujifilmProtocol.Shared.identityCharacteristic:
            subscribeNotificationsThenReady()
        default:
            break
        }
    }

    func subscribeNotificationsThenReady() {
        // Subscribe to the two characteristics we actually need.
        if let not1 = characteristic(FujifilmProtocol.Shared.notify1) {
            peripheral?.setNotifyValue(true, for: not1)
        }
        if let geo = characteristic(FujifilmProtocol.Shared.geotagUpdate) {
            peripheral?.setNotifyValue(true, for: geo)
        }
    }

    func advanceHandshake(afterSubscribing uuid: CBUUID) {
        guard uuid == FujifilmProtocol.Shared.geotagUpdate else { return }
        // Secure cameras want the geotag sync interval configured.
        if pairedCamera?.variant == .secure,
           let interval = characteristic(FujifilmProtocol.Secure.geotagSyncIntervalCharacteristic) {
            peripheral?.writeValue(FujifilmProtocol.geotagSyncIntervalPayload,
                                   for: interval, type: .withResponse)
        }
        markReady()
    }

    func markReady() {
        guard !handshakeComplete else { return }
        handshakeComplete = true
        isPairingFlow = false
        state = .ready
        log("Ready — feeding GPS to \(pairedCamera?.name ?? "camera").")
        // Push an immediate fix so the first shutter is already tagged.
        sendGeotag()
    }
}

// MARK: - Advertisement parsing

private extension FujifilmCameraService {
    static func parseFujifilm(
        advertisementData: [String: Any],
        peripheral: CBPeripheral,
        rssi: NSNumber
    ) -> DiscoveredCamera? {
        guard let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
              mfg.count >= 3 else { return nil }
        let companyID = UInt16(mfg[0]) | (UInt16(mfg[1]) << 8)
        guard companyID == FujifilmProtocol.companyID else { return nil }

        let typeByte = mfg[2]
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name ?? "FUJIFILM Camera"

        // Distinguish Secure vs Basic by advertised service / payload shape.
        let looksSecure = services.contains(FujifilmProtocol.Secure.advertisedService)
            || mfg.count == 8
        let looksBasicToken = typeByte == FujifilmProtocol.Basic.advTypeToken
            && (services.contains(FujifilmProtocol.Basic.advertisedService)
                || services.contains(FujifilmProtocol.Basic.xappService)
                || mfg.count == 7)

        let variant: CameraVariant
        var token: Data?
        var serial: Data?
        if looksSecure {
            variant = .secure
            if mfg.count >= 8 { serial = mfg.subdata(in: 3 ..< 8) }
        } else if looksBasicToken {
            variant = .basic
            if mfg.count >= 7 { token = mfg.subdata(in: 3 ..< 7) }
        } else {
            // Unknown Fujifilm payload — default to Secure (modern bodies).
            variant = .secure
        }

        return DiscoveredCamera(
            id: peripheral.identifier,
            name: name,
            variant: variant,
            token: token,
            serial: serial,
            rssi: rssi.intValue
        )
    }
}
