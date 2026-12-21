//
//  CameraDriver.swift
//  Koma
//
//  Fujifilm BLE handshake and geotagging driver interface.
//  `GeotagCameraService` owns the single CoreBluetooth central, state restoration,
//  and GATTClient bridge for FujiKit flows; `FujifilmDriver` drives the Secure/Basic
//  registration handshake and pull-based EXIF coordinate delivery.
//

import CoreBluetooth
import CoreLocation
import Foundation

/// Services the central exposes to `FujifilmDriver` during a connection.
@MainActor
protocol DriverHost: AnyObject {
    var peripheral: CBPeripheral? { get }
    var currentLocation: CLLocation? { get }
    var writesSpeed: Bool { get }
    var identityName: String { get }

    func characteristic(_ uuid: CBUUID) -> CBCharacteristic?
    func driverDidBecomeReady()
    func driverDidSendGeotag(_ coordinate: CLLocationCoordinate2D)
    func driverLog(_ message: String)
}

@MainActor
protocol CameraDriver: AnyObject {
    func start()
    func pushGeotag()
    func didUpdateValue(for uuid: CBUUID, bytes: [UInt8])
    func didWriteValue(for uuid: CBUUID, error: Error?)
    func didUpdateNotificationState(for uuid: CBUUID, error: Error?)
}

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
