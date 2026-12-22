//
//  GeotagCameraService.swift
//  Koma
//
//  Single persistent CoreBluetooth central for Fujifilm X & GFX bodies.
//  Owns scan/pair/auto-reconnect + CoreBluetooth state restoration, drives
//  pull-based EXIF geotagging via `FujifilmDriver`, AND bridges the live
//  peripheral as a `FujiKit.GATTClient` so Wi-Fi wakeup (`FujiWifiWake`),
//  BLE settings backup (`FujiBLEFlows.backupSettings`), and camera identity
//  queries share the exact same Bluetooth link with zero disconnects.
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
    // MARK: Observable state

    @Published private(set) var state: CameraConnectionState = .noCamera {
        didSet { if state != .ready { batteryPercent = nil } }
    }
    @Published private(set) var pairedCamera: PairedCamera? {
        didSet {
            if oldValue?.identifier != pairedCamera?.identifier {
                lastSyncDate = nil
                lastSentCoordinate = nil
                syncCount = 0
            }
        }
    }
    @Published private(set) var discoveredCameras: [DiscoveredCamera] = []
    @Published private(set) var isScanningForPairing = false
    @Published private(set) var lastSyncDate: Date?
    @Published private(set) var lastSentCoordinate: CLLocationCoordinate2D?
    @Published private(set) var syncCount = 0
    @Published private(set) var batteryPercent: Int?
    private let batteryLevel = CBUUID(string: "2A19")
    @Published private(set) var firmwareVersion: String?
    @Published private(set) var reportedModel: String?
    /// Master switch: when false, Koma stands fully down (no BLE, no location).
    @Published private(set) var isActive: Bool = PairedCameraStore.backgroundActive

    /// Provider for the latest location, queried lazily when needed.
    var locationProvider: (() -> CLLocation?)?
    /// Log sink (line-oriented), main actor.
    var onLog: ((String) -> Void)?

    /// Bridge exposing Koma's active BLE connection to FujiKit's BLE flows
    /// (`FujiWifiWake`, `FujiBLEFlows.backupSettings`, `FujiBLEFlows.identity`).
    private(set) lazy var gattClient: KomaGATTBridge = KomaGATTBridge(service: self)

    // MARK: CoreBluetooth

    private static let restoreIdentifier = "net.danielz.Koma.central"
    private var central: CBCentralManager!
    private(set) var peripheral: CBPeripheral?

    /// Discovered characteristics keyed by `CBUUID` and lowercase 128-bit UUID string.
    private var characteristicsByUUID: [CBUUID: CBCharacteristic] = [:]
    private var characteristicsByNormalized: [String: CBCharacteristic] = [:]
    private var pendingServiceDiscoveries = 0

    private var driver: FujifilmDriver?

    // MARK: Async GATT bridge state (for FujiKit flows sharing this link)

    private struct ValueWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Data?, Never>
    }

    private var readWaiters: [String: [CheckedContinuation<Data, any Error>]] = [:]
    private var writeWaiters: [String: [CheckedContinuation<Void, any Error>]] = [:]
    private var notifyStateWaiters: [String: [CheckedContinuation<Bool, Never>]] = [:]
    private var valueWaiters: [String: [ValueWaiter]] = [:]
    private var bufferedNotifications: [String: [Data]] = [:]

    // MARK: Lifecycle

    func bootstrap() {
        guard central == nil else { return }
        pairedCamera = PairedCameraStore.load()
        central = CBCentralManager(
            delegate: self,
            queue: nil,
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
            log("[Debug] Populated \(discoveredCameras.count) mock Fujifilm cameras for pairing preview")
            return
        }
        #endif
        guard central?.state == .poweredOn else { return }
        discoveredCameras = []
        isScanningForPairing = true
        log("Scanning for Fujifilm cameras to pair…")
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

    func pair(with discovered: DiscoveredCamera) {
        stopPairingScan()
        central?.stopScan()
        #if DEBUG
        if central?.state != .poweredOn {
            let camera = PairedCamera(
                identifier: discovered.id,
                name: discovered.name,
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
            fujifilmVariant: discovered.fujifilmVariant,
            token: discovered.token,
            serial: discovered.serial
        )
        pairedCamera = camera
        PairedCameraStore.save(camera)
        connect(to: p)
    }

    func forget() {
        cancelAllGATTWaiters(reason: "camera forgotten")
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        characteristicsByUUID = [:]
        characteristicsByNormalized = [:]
        driver = nil
        pairedCamera = nil
        firmwareVersion = nil
        reportedModel = nil
        PairedCameraStore.clear()
        state = .noCamera
        log("Forgot paired camera.")
    }

    // MARK: Auto-connect

    func connectPairedIfNeeded() {
        guard isActive else { state = pairedCamera == nil ? .noCamera : .paused; return }
        guard central?.state == .poweredOn else { return }
        guard let paired = pairedCamera else { state = .noCamera; return }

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
            log("Searching for \(paired.displayName)…")
            state = .searching
            central.scanForPeripherals(withServices: nil, options: nil)
        }
    }

    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        PairedCameraStore.backgroundActive = active
        if active {
            log("Koma resumed.")
            connectPairedIfNeeded()
        } else {
            log("Koma paused — standing down (no Bluetooth, no location).")
            cancelAllGATTWaiters(reason: "paused by user")
            central?.stopScan()
            if let peripheral { central?.cancelPeripheralConnection(peripheral) }
            peripheral = nil
            characteristicsByUUID = [:]
            characteristicsByNormalized = [:]
            driver = nil
            state = pairedCamera == nil ? .noCamera : .paused
        }
    }

    private func connect(to p: CBPeripheral) {
        cancelAllGATTWaiters(reason: "reconnecting")
        peripheral = p
        p.delegate = self
        characteristicsByUUID = [:]
        characteristicsByNormalized = [:]
        driver = nil
        state = .connecting
        central.connect(p, options: [
            CBConnectPeripheralOptionNotifyOnDisconnectionKey: true,
        ])
    }

    // MARK: Geotag trigger

    func locationUpdated() {
        guard state == .ready else { return }
        driver?.pushGeotag()
    }

    // MARK: GATTClient operations (used by KomaGATTBridge)

    var isLinkUpForGATT: Bool {
        peripheral?.state == .connected && state == .ready
    }

    var maximumWriteLengthForGATT: Int? {
        peripheral?.maximumWriteValueLength(for: .withResponse)
    }

    func gattHas(_ uuidString: String) -> Bool {
        characteristicsByNormalized[FujiBLE.normalize(uuidString)] != nil
    }

    func gattRead(_ uuidString: String) async throws -> Data {
        let key = FujiBLE.normalize(uuidString)
        guard let peripheral, peripheral.state == .connected else {
            throw FujiBLEError.disconnected("no active Bluetooth link")
        }
        guard let char = characteristicsByNormalized[key] else {
            throw FujiBLEError.missingCharacteristic(uuidString)
        }
        return try await withCheckedThrowingContinuation { cont in
            readWaiters[key, default: []].append(cont)
            peripheral.readValue(for: char)
        }
    }

    func gattWrite(_ uuidString: String, value: Data, withResponse: Bool) async throws {
        let key = FujiBLE.normalize(uuidString)
        guard let peripheral, peripheral.state == .connected else {
            throw FujiBLEError.disconnected("no active Bluetooth link")
        }
        guard let char = characteristicsByNormalized[key] else {
            throw FujiBLEError.missingCharacteristic(uuidString)
        }
        if !withResponse {
            peripheral.writeValue(value, for: char, type: .withoutResponse)
            return
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
            writeWaiters[key, default: []].append(cont)
            peripheral.writeValue(value, for: char, type: .withResponse)
        }
    }

    func gattSubscribe(_ uuidString: String) async -> Bool {
        let key = FujiBLE.normalize(uuidString)
        guard let peripheral, peripheral.state == .connected,
              let char = characteristicsByNormalized[key] else {
            return false
        }
        guard char.properties.contains(.notify) || char.properties.contains(.indicate) else {
            return false
        }
        if char.isNotifying { return true }
        return await withCheckedContinuation { cont in
            notifyStateWaiters[key, default: []].append(cont)
            peripheral.setNotifyValue(true, for: char)
        }
    }

    func gattNextValue(_ uuidString: String, timeout: Duration) async -> Data? {
        let key = FujiBLE.normalize(uuidString)
        if var queue = bufferedNotifications[key], !queue.isEmpty {
            let first = queue.removeFirst()
            bufferedNotifications[key] = queue
            return first
        }
        guard peripheral?.state == .connected else { return nil }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
                valueWaiters[key, default: []].append(ValueWaiter(id: waiterID, continuation: cont))
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.expireValueWaiter(key: key, id: waiterID)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.expireValueWaiter(key: key, id: waiterID)
            }
        }
    }

    func gattDrain(_ uuidString: String) -> [Data] {
        let key = FujiBLE.normalize(uuidString)
        return bufferedNotifications.removeValue(forKey: key) ?? []
    }

    private func expireValueWaiter(key: String, id: UUID) {
        guard var list = valueWaiters[key],
              let idx = list.firstIndex(where: { $0.id == id }) else { return }
        let waiter = list.remove(at: idx)
        valueWaiters[key] = list.isEmpty ? nil : list
        waiter.continuation.resume(returning: nil)
    }

    private func cancelAllGATTWaiters(reason: String) {
        let err = FujiBLEError.disconnected(reason)
        for (_, list) in readWaiters {
            for cont in list { cont.resume(throwing: err) }
        }
        readWaiters.removeAll()

        for (_, list) in writeWaiters {
            for cont in list { cont.resume(throwing: err) }
        }
        writeWaiters.removeAll()

        for (_, list) in notifyStateWaiters {
            for cont in list { cont.resume(returning: false) }
        }
        notifyStateWaiters.removeAll()

        for (_, list) in valueWaiters {
            for waiter in list { waiter.continuation.resume(returning: nil) }
        }
        valueWaiters.removeAll()

        bufferedNotifications.removeAll()
    }

    // MARK: Helpers

    private func log(_ message: String) {
        print("📷 \(message)")
        onLog?(message)
    }

    private func refreshDeviceIdentity() {
        Task { [weak self] in
            guard let self else { return }
            let info = await FujiBLEFlows.identity(self.gattClient)
            if let model = info["model"], !model.isEmpty {
                self.reportedModel = model
            }
            if let fw = info["firmware"], !fw.isEmpty {
                self.firmwareVersion = fw
                self.log("Camera firmware: \(fw)")
            }
        }
    }
}

// MARK: - FujiKit GATTClient Bridge

/// Bridges Koma's persistent `@MainActor` `GeotagCameraService` into `FujiKit.GATTClient`
/// so Wi-Fi wakeup, BLE settings backup, and device info queries run over the same BLE link.
final class KomaGATTBridge: GATTClient, @unchecked Sendable {
    private weak var service: GeotagCameraService?

    init(service: GeotagCameraService) {
        self.service = service
    }

    func has(_ characteristic: String) async -> Bool {
        await MainActor.run { service?.gattHas(characteristic) ?? false }
    }

    func read(_ characteristic: String) async throws -> Data {
        guard let service else { throw FujiBLEError.disconnected("service released") }
        return try await service.gattRead(characteristic)
    }

    func write(_ characteristic: String, _ value: Data) async throws {
        guard let service else { throw FujiBLEError.disconnected("service released") }
        try await service.gattWrite(characteristic, value: value, withResponse: true)
    }

    func writeCommand(_ characteristic: String, _ value: Data) async throws {
        guard let service else { throw FujiBLEError.disconnected("service released") }
        try await service.gattWrite(characteristic, value: value, withResponse: false)
    }

    @discardableResult
    func subscribe(_ characteristic: String) async -> Bool {
        guard let service else { return false }
        return await service.gattSubscribe(characteristic)
    }

    func nextValue(_ characteristic: String, timeout: Duration) async -> Data? {
        guard let service else { return nil }
        return await service.gattNextValue(characteristic, timeout: timeout)
    }

    func drain(_ characteristic: String) async -> [Data] {
        await MainActor.run { service?.gattDrain(characteristic) ?? [] }
    }

    var isLinkUp: Bool {
        get async {
            await MainActor.run { service?.isLinkUpForGATT ?? false }
        }
    }

    var maximumWriteLength: Int? {
        get async {
            await MainActor.run { service?.maximumWriteLengthForGATT }
        }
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
        lastSyncDate = nil
        state = .ready
        log("Ready — feeding GPS to \(pairedCamera?.displayName ?? "camera").")
        driver?.pushGeotag()
        if let level = characteristicsByUUID[batteryLevel] {
            if level.properties.contains(.read) { peripheral?.readValue(for: level) }
            if level.properties.contains(.notify) { peripheral?.setNotifyValue(true, for: level) }
        }
        refreshDeviceIdentity()
    }

    func driverDidSendGeotag(_ coordinate: CLLocationCoordinate2D) {
        guard state == .ready else { return }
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
                cancelAllGATTWaiters(reason: "Bluetooth powered off")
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
                    log("Found \(info.displayName) [\(info.fujifilmVariant.rawValue)]")
                }
            } else if isActive, let paired = pairedCamera, peripheral.identifier == paired.identifier {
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
            cancelAllGATTWaiters(reason: "connect failed")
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
            cancelAllGATTWaiters(reason: error?.localizedDescription ?? "disconnected")
            driver = nil
            characteristicsByUUID = [:]
            characteristicsByNormalized = [:]
            guard isActive, pairedCamera != nil else {
                state = pairedCamera == nil ? .noCamera : .paused
                return
            }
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
                characteristicsByNormalized[FujiBLE.normalize(characteristic.uuid.uuidString)] = characteristic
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
            let key = FujiBLE.normalize(characteristic.uuid.uuidString)
            let data = characteristic.value ?? Data()

            // 1. Complete any pending async GATT read first.
            if var waiters = readWaiters[key], !waiters.isEmpty {
                let first = waiters.removeFirst()
                readWaiters[key] = waiters.isEmpty ? nil : waiters
                if let error {
                    first.resume(throwing: error)
                } else {
                    first.resume(returning: data)
                }
                return
            }

            guard error == nil else { return }

            if characteristic.uuid == batteryLevel, state == .ready, self.peripheral === peripheral,
               let percent = data.first, percent <= 100 {
                batteryPercent = Int(percent)
                return
            }

            // 2. Deliver notification to Koma's Fujifilm geotag driver.
            driver?.didUpdateValue(for: characteristic.uuid, bytes: [UInt8](data))

            // 3. Deliver to any waiting FujiKit async flow (e.g., AP_STATE / FILE_TRANSACTION_STATE),
            //    or buffer FIFO for upcoming nextValue() calls.
            if var waiters = valueWaiters[key], !waiters.isEmpty {
                let waiter = waiters.removeFirst()
                valueWaiters[key] = waiters.isEmpty ? nil : waiters
                waiter.continuation.resume(returning: data)
            } else {
                var queue = bufferedNotifications[key] ?? []
                queue.append(data)
                if queue.count > 128 { queue.removeFirst(queue.count - 128) }
                bufferedNotifications[key] = queue
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        MainActor.assumeIsolated {
            let key = FujiBLE.normalize(characteristic.uuid.uuidString)
            if var waiters = writeWaiters[key], !waiters.isEmpty {
                let first = waiters.removeFirst()
                writeWaiters[key] = waiters.isEmpty ? nil : waiters
                if let error {
                    first.resume(throwing: error)
                } else {
                    first.resume()
                }
                return
            }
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
            let key = FujiBLE.normalize(characteristic.uuid.uuidString)
            if let waiters = notifyStateWaiters[key], !waiters.isEmpty {
                let ok = error == nil && characteristic.isNotifying
                for cont in waiters { cont.resume(returning: ok) }
                notifyStateWaiters[key] = nil
            }
            driver?.didUpdateNotificationState(for: characteristic.uuid, error: error)
        }
    }
}

// MARK: - Handshake bootstrap

private extension GeotagCameraService {
    func beginHandshake() {
        guard let paired = pairedCamera else { return }
        let driver = FujifilmDriver(host: self, camera: paired)
        self.driver = driver
        log("Starting Fujifilm handshake…")
        driver.start()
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
