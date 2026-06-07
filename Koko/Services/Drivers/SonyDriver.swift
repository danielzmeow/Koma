//
//  SonyDriver.swift
//  Koko
//
//  Sony Alpha / ZV geotag driver. Push-based: once the camera's location
//  service is allowed and enabled, we stream coordinate packets while connected.
//
//  Reading the (encrypted) location-toggle characteristics triggers iOS BLE
//  bonding, matching furble's explicit `secureConnection()` step.
//

import CoreBluetooth
import CoreLocation
import Foundation

@MainActor
final class SonyDriver: BaseCameraDriver, CameraDriver {
    let delivery: GeotagDelivery = .push

    private var allowReady = false
    private var enableReady = false
    private var ready = false

    // MARK: Handshake

    func start() {
        guard characteristic(SonyProtocol.geoService) != nil ||
              characteristic(SonyProtocol.geoAllowCharacteristic) != nil else {
            log("Sony location service not found on this camera.")
            return
        }
        log("Enabling Sony location service…")
        // Read current allow/enable state; reads trigger bonding when required.
        read(SonyProtocol.geoAllowCharacteristic)
        read(SonyProtocol.geoEnableCharacteristic)
    }

    func didUpdateValue(for uuid: CBUUID, bytes: [UInt8]) {
        switch uuid {
        case SonyProtocol.geoAllowCharacteristic:
            if bytes.first == SonyProtocol.locationAllow {
                allowReady = true
                checkReady()
            } else {
                write(Data([SonyProtocol.locationAllow]), to: SonyProtocol.geoAllowCharacteristic)
            }
        case SonyProtocol.geoEnableCharacteristic:
            if bytes.first == SonyProtocol.locationEnable {
                enableReady = true
                checkReady()
            } else {
                write(Data([SonyProtocol.locationEnable]), to: SonyProtocol.geoEnableCharacteristic)
            }
        default:
            break
        }
    }

    func didWriteValue(for uuid: CBUUID, error: Error?) {
        guard error == nil else {
            log("Sony location write failed: \(error!.localizedDescription)")
            return
        }
        switch uuid {
        case SonyProtocol.geoAllowCharacteristic:
            allowReady = true
            checkReady()
        case SonyProtocol.geoEnableCharacteristic:
            enableReady = true
            checkReady()
        default:
            break
        }
    }

    // MARK: Geotag delivery

    func pushGeotag() {
        guard ready,
              characteristic(SonyProtocol.geoUpdateCharacteristic) != nil,
              let location = host.currentLocation else { return }
        let packet = SonyProtocol.geoPacket(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            date: Date()
        )
        write(packet, to: SonyProtocol.geoUpdateCharacteristic)
        host.driverDidSendGeotag(location.coordinate)
    }

    private func checkReady() {
        guard allowReady, enableReady, !ready else { return }
        ready = true
        host.driverDidBecomeReady()
    }
}
