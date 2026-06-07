//
//  CanonDriver.swift
//  Koko
//
//  Canon EOS / PowerShot "smart device" geotag driver. Push-based with a
//  user-confirmed pairing step: we identify ourselves, the user accepts the
//  prompt on the camera body, then we switch the camera to shooting mode and
//  stream coordinates once the camera enables its location service.
//
//  Mirrors furble's CanonEOSSmart connect sequence; iOS performs the just-works
//  bonding automatically when an encrypted characteristic is accessed.
//

import CoreBluetooth
import CoreLocation
import Foundation

@MainActor
final class CanonDriver: BaseCameraDriver, CameraDriver {
    let delivery: GeotagDelivery = .push

    private enum Phase {
        case identifying     // writing the identity sequence
        case awaitingAccept  // waiting for the user to confirm on the camera
        case finalizing      // post-pair: identity ack + mode switch
        case connected
    }

    private var phase: Phase = .identifying
    private var identifySteps: [(CBUUID, Data)] = []
    private var finalizeSteps: [(CBUUID, Data)] = []
    private var stepIndex = 0
    private var geoEnabled = false

    // MARK: Handshake

    func start() {
        guard characteristic(CanonProtocol.nameCharacteristic) != nil else {
            log("Canon primary service not found on this camera.")
            return
        }
        log("Identifying to Canon camera…")

        let name = Data(host.identityName.utf8)
        let uuid = PairedCameraStore.clientUUID128
        identifySteps = [
            (CanonProtocol.nameCharacteristic, CanonProtocol.prefixed(0x01, name)),
            (CanonProtocol.identityCharacteristic, CanonProtocol.prefixed(0x03, uuid)),
            (CanonProtocol.identityCharacteristic, CanonProtocol.prefixed(0x04, name)),
            (CanonProtocol.identityCharacteristic, CanonProtocol.prefixed(0x05, Data([0x02]))),
        ]
        phase = .identifying
        stepIndex = 0

        // Subscribe for the pairing result, then begin the identity writes.
        subscribe(CanonProtocol.nameCharacteristic)
    }

    func didUpdateNotificationState(for uuid: CBUUID, error: Error?) {
        guard error == nil else { return }
        if uuid == CanonProtocol.nameCharacteristic, phase == .identifying, stepIndex == 0 {
            sendNextIdentifyStep()
        }
    }

    func didWriteValue(for uuid: CBUUID, error: Error?) {
        if let error {
            log("Canon write failed for \(uuid): \(error.localizedDescription)")
            return
        }
        switch phase {
        case .identifying:
            sendNextIdentifyStep()
        case .finalizing:
            sendNextFinalizeStep()
        default:
            break
        }
    }

    func didUpdateValue(for uuid: CBUUID, bytes: [UInt8]) {
        switch uuid {
        case CanonProtocol.nameCharacteristic:
            guard phase == .awaitingAccept, let result = bytes.first else { return }
            if result == CanonProtocol.pairAccept {
                log("Canon pairing accepted.")
                beginFinalize()
            } else if result == CanonProtocol.pairReject {
                log("Canon pairing rejected on the camera.")
            }
        case CanonProtocol.geoIndication:
            switch bytes.first {
            case CanonProtocol.geoRequest:
                write(Data(CanonProtocol.geoEnable), to: CanonProtocol.geoCharacteristic)
            case CanonProtocol.geoSuccess:
                geoEnabled = true
                log("Canon location service enabled.")
                pushGeotag()
            default:
                break
            }
        default:
            break
        }
    }

    // MARK: Geotag delivery

    func pushGeotag() {
        guard geoEnabled,
              characteristic(CanonProtocol.geoCharacteristic) != nil,
              let location = host.currentLocation else { return }
        let packet = CanonProtocol.geoPacket(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            altitude: location.altitude,
            date: Date()
        )
        write(packet, to: CanonProtocol.geoCharacteristic)
        host.driverDidSendGeotag(location.coordinate)
    }

    // MARK: Steps

    private func sendNextIdentifyStep() {
        guard stepIndex < identifySteps.count else {
            phase = .awaitingAccept
            log("Confirm the pairing request on your camera.")
            return
        }
        let (uuid, data) = identifySteps[stepIndex]
        stepIndex += 1
        write(data, to: uuid)
    }

    private func beginFinalize() {
        // Subscribe for location requests, then ack identity + switch to shoot mode.
        subscribe(CanonProtocol.geoIndication)
        finalizeSteps = [
            (CanonProtocol.identityCharacteristic, Data([0x01])),
            (CanonProtocol.modeCharacteristic, Data([CanonProtocol.modeShoot])),
        ]
        stepIndex = 0
        phase = .finalizing
        sendNextFinalizeStep()
    }

    private func sendNextFinalizeStep() {
        guard stepIndex < finalizeSteps.count else {
            phase = .connected
            host.driverDidBecomeReady()
            return
        }
        let (uuid, data) = finalizeSteps[stepIndex]
        stepIndex += 1
        write(data, to: uuid)
    }
}
