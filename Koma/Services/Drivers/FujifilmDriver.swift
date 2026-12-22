//
//  FujifilmDriver.swift
//  Koma
//
//  Fujifilm X / GFX geotag driver. Pull-based: the camera periodically asks for
//  a coordinate on the geotag-update characteristic and Koma answers immediately.
//  Handles both Secure (1.30+ bonded) and legacy Basic (4-byte token) handshakes.
//

import CoreBluetooth
import CoreLocation
import Foundation
import FujiKit

@MainActor
final class FujifilmDriver: BaseCameraDriver, CameraDriver {
    private var pendingFix: CLLocation?
    private var needsLatestFix = false
    private var handshakeComplete = false
    private var variant: CameraVariant { camera.fujifilmVariant }

    // MARK: Handshake

    func start() {
        log("Beginning Fujifilm \(variant.rawValue) handshake…")
        switch variant {
        case .secure:
            if characteristic(FujifilmProtocol.Secure.statusCharacteristic) != nil {
                read(FujifilmProtocol.Secure.statusCharacteristic)
            } else {
                log("Status characteristic missing; subscribing directly.")
                subscribeNotifications()
            }
        case .basic:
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
                if handshakeComplete { pushGeotag() } else { markReady() }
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
        if uuid == FujifilmProtocol.Shared.geotagCharacteristic {
            let fix = pendingFix
            pendingFix = nil
            if error == nil, let fix { host.driverDidSendGeotag(fix.coordinate) }
            if needsLatestFix {
                needsLatestFix = false
                pushGeotag()
            }
            return
        }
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
              peripheral?.state == .connected,
              let location = host.currentLocation,
              location.horizontalAccuracy >= 0,
              abs(location.timestamp.timeIntervalSinceNow) < 30 else { return }
        guard pendingFix == nil else {
            needsLatestFix = true
            return
        }
        pendingFix = location
        let speed = host.writesSpeed ? max(location.speed, 0) : nil
        let packet = FujifilmProtocol.geotagPacket(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            altitude: location.altitude,
            date: Date(),
            speed: speed
        )
        write(packet, to: FujifilmProtocol.Shared.geotagCharacteristic)
    }

    // MARK: Steps

    private func handleStatusRead(_ bytes: [UInt8]) {
        guard bytes.count >= 3 else { subscribeNotifications(); return }
        let ack = Data([bytes[0], bytes[1], bytes[2], 0x20])
        write(ack, to: FujifilmProtocol.Secure.statusCharacteristic)
    }

    private func writeIdentity() {
        guard characteristic(FujifilmProtocol.Shared.identityCharacteristic) != nil else {
            subscribeNotifications()
            return
        }
        // Use FujiKit's NUL-terminated UTF-8 encoder (max 30 bytes) so BLE and PTP/IP names match.
        write(FujiBLE.encodeClientName(host.identityName), to: FujifilmProtocol.Shared.identityCharacteristic)
    }

    private func subscribeNotifications() {
        subscribe(FujifilmProtocol.Shared.indicator1)
        subscribe(FujifilmProtocol.Shared.notify1)
        subscribe(FujifilmProtocol.Shared.geotagUpdate)
    }

    private func markReady() {
        guard !handshakeComplete else { return }
        handshakeComplete = true
        host.driverDidBecomeReady()
    }
}
