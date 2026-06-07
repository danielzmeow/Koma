//
//  CameraDriver.swift
//  Koko
//
//  Brand-agnostic plumbing for the per-camera BLE geotag dialects.
//
//  `GeotagCameraService` owns the CoreBluetooth central, the active peripheral
//  and its characteristics, and the connection state machine that is common to
//  every brand. Everything brand-specific — the handshake and the coordinate
//  packet format — lives behind `CameraDriver`. The service routes raw BLE
//  callbacks to the active driver, and the driver calls back through
//  `DriverHost` to write characteristics, log, and report readiness.
//

import CoreBluetooth
import CoreLocation
import Foundation

/// How a camera obtains coordinates from the phone.
enum GeotagDelivery {
    /// The camera asks for a fix via a notification; we answer. (Fujifilm)
    case pull
    /// We push fixes on a timer once geotagging is enabled. (Sony, Canon)
    case push
}

/// Services the central exposes to a brand driver during a connection.
@MainActor
protocol DriverHost: AnyObject {
    var peripheral: CBPeripheral? { get }
    var currentLocation: CLLocation? { get }
    var writesSpeed: Bool { get }
    var identityName: String { get }

    func characteristic(_ uuid: CBUUID) -> CBCharacteristic?
    /// Driver finished its handshake; the link is live and feeding coordinates.
    func driverDidBecomeReady()
    /// Driver wrote a coordinate to the camera (for UI counters).
    func driverDidSendGeotag(_ coordinate: CLLocationCoordinate2D)
    func driverLog(_ message: String)
}

/// A brand-specific connection + geotag dialect.
@MainActor
protocol CameraDriver: AnyObject {
    /// Whether the camera pulls fixes on request or expects periodic pushes.
    var delivery: GeotagDelivery { get }

    /// All characteristics have been discovered — begin the handshake.
    func start()

    /// Push the latest fix to the camera. Called by the service on a timer
    /// (push delivery), on a fresh location, and once at ready.
    func pushGeotag()

    // MARK: BLE event routing (default no-ops; override what you need)
    func didUpdateValue(for uuid: CBUUID, bytes: [UInt8])
    func didWriteValue(for uuid: CBUUID, error: Error?)
    func didUpdateNotificationState(for uuid: CBUUID, error: Error?)
}

extension CameraDriver {
    func didUpdateValue(for uuid: CBUUID, bytes: [UInt8]) {}
    func didWriteValue(for uuid: CBUUID, error: Error?) {}
    func didUpdateNotificationState(for uuid: CBUUID, error: Error?) {}
}

/// Builds the right driver for a paired camera's brand.
enum CameraDriverFactory {
    @MainActor
    static func make(for camera: PairedCamera, host: DriverHost) -> CameraDriver {
        switch camera.brand {
        case .fujifilm: return FujifilmDriver(host: host, camera: camera)
        case .sony: return SonyDriver(host: host, camera: camera)
        case .canon: return CanonDriver(host: host, camera: camera)
        }
    }
}

/// Shared convenience for concrete drivers: characteristic lookup, writes, logging.
@MainActor
class BaseCameraDriver {
    unowned let host: DriverHost
    let camera: PairedCamera

    init(host: DriverHost, camera: PairedCamera) {
        self.host = host
        self.camera = camera
    }

    var peripheral: CBPeripheral? { host.peripheral }

    func characteristic(_ uuid: CBUUID) -> CBCharacteristic? { host.characteristic(uuid) }

    func write(_ data: Data, to uuid: CBUUID, response: Bool = true) {
        guard let characteristic = host.characteristic(uuid), let peripheral else { return }
        peripheral.writeValue(data, for: characteristic, type: response ? .withResponse : .withoutResponse)
    }

    func read(_ uuid: CBUUID) {
        guard let characteristic = host.characteristic(uuid), let peripheral else { return }
        peripheral.readValue(for: characteristic)
    }

    func subscribe(_ uuid: CBUUID) {
        guard let characteristic = host.characteristic(uuid), let peripheral else { return }
        peripheral.setNotifyValue(true, for: characteristic)
    }

    func log(_ message: String) { host.driverLog(message) }
}
