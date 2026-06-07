//
//  FujifilmDriver.swift
//  Koko
//
//  Fujifilm X / GFX geotag driver. Pull-based: the camera periodically asks for
//  a coordinate on the geotag-update characteristic and we answer. Handles both
//  the modern Secure (bonded) and legacy Basic (token) handshakes.
//

import CoreBluetooth
import CoreLocation
import Foundation

@MainActor
final class FujifilmDriver: BaseCameraDriver, CameraDriver {
    let delivery: GeotagDelivery = .pull

    private var handshakeComplete = false
    private var variant: CameraVariant { camera.fujifilmVariant ?? .secure }

    // MARK: Handshake

    func start() {
        log("Beginning Fujifilm \(variant.rawValue) handshake…")
        switch variant {
        case .secure:
            // Reading the (encrypted) status characteristic triggers iOS bonding.
            if characteristic(FujifilmProtocol.Secure.statusCharacteristic) != nil {
                read(FujifilmProtocol.Secure.statusCharacteristic)
            } else {
                log("Status characteristic missing; subscribing directly.")
                subscribeNotifications()
            }
        case .basic:
            // Write the 4-byte pairing token, then identify.
            if let token = camera.token,
               characteristic(FujifilmProtocol.Shared.pairTokenCharacteristic) != nil {
                write(token, to: FujifilmProtocol.Shared.pairTokenCharacteristic)
            } else {
                writeIdentity()
            }
        }
    }

    func didUpdateValue(for uuid: CBUUID, bytes: [UInt8]) {
        switch uuid {
        case FujifilmProtocol.Secure.statusCharacteristic:
            handleStatusRead(bytes)
        case FujifilmProtocol.Shared.geotagUpdate:
            if bytes.starts(with: FujifilmProtocol.Signal.geotagRequested) {
                // The camera asking us for coordinates is definitive proof the
                // link is live, so promote to ready and answer immediately.
                markReady()
                pushGeotag()
            }
        case FujifilmProtocol.Shared.notify1:
            if bytes.starts(with: FujifilmProtocol.Signal.configured) {
                log("Camera reports configured.")
            }
        default:
            break
        }
    }

    func didWriteValue(for uuid: CBUUID, error: Error?) {
        guard error == nil else { return }
        switch uuid {
        case FujifilmProtocol.Secure.statusCharacteristic,
             FujifilmProtocol.Shared.pairTokenCharacteristic:
            writeIdentity()
        case FujifilmProtocol.Shared.identityCharacteristic:
            subscribeNotifications()
        default:
            break
        }
    }

    func didUpdateNotificationState(for uuid: CBUUID, error: Error?) {
        guard uuid == FujifilmProtocol.Shared.geotagUpdate else { return }
        // Secure cameras want the geotag sync interval configured.
        if variant == .secure,
           characteristic(FujifilmProtocol.Secure.geotagSyncIntervalCharacteristic) != nil {
            write(FujifilmProtocol.geotagSyncIntervalPayload,
                  to: FujifilmProtocol.Secure.geotagSyncIntervalCharacteristic)
        }
        markReady()
    }

    // MARK: Geotag delivery

    func pushGeotag() {
        guard handshakeComplete,
              characteristic(FujifilmProtocol.Shared.geotagCharacteristic) != nil,
              let location = host.currentLocation else { return }
        let speed = host.writesSpeed ? max(location.speed, 0) : nil
        let packet = FujifilmProtocol.geotagPacket(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            altitude: location.altitude,
            date: Date(),
            speed: speed
        )
        write(packet, to: FujifilmProtocol.Shared.geotagCharacteristic)
        host.driverDidSendGeotag(location.coordinate)
    }

    // MARK: Steps

    private func handleStatusRead(_ bytes: [UInt8]) {
        guard bytes.count >= 3 else { subscribeNotifications(); return }
        // Echo first three bytes, set the ack flag byte to 0x20.
        let ack = Data([bytes[0], bytes[1], bytes[2], 0x20])
        write(ack, to: FujifilmProtocol.Secure.statusCharacteristic)
    }

    private func writeIdentity() {
        guard characteristic(FujifilmProtocol.Shared.identityCharacteristic) != nil else {
            subscribeNotifications()
            return
        }
        write(Data(host.identityName.utf8), to: FujifilmProtocol.Shared.identityCharacteristic)
    }

    private func subscribeNotifications() {
        subscribe(FujifilmProtocol.Shared.notify1)
        subscribe(FujifilmProtocol.Shared.geotagUpdate)
    }

    private func markReady() {
        guard !handshakeComplete else { return }
        handshakeComplete = true
        host.driverDidBecomeReady()
    }
}
