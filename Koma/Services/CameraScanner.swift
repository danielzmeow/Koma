//
//  CameraScanner.swift
//  Koma
//
//  Parses Fujifilm BLE advertisements into a `DiscoveredCamera`, using FujiKit.
//

import CoreBluetooth
import Foundation
import FujiKit

/// A Fujifilm camera discovered during a pairing scan.
struct DiscoveredCamera: Identifiable, Equatable {
    let id: UUID
    let name: String
    let fujifilmVariant: CameraVariant
    let token: Data?
    let serial: Data?
    let rssi: Int

    /// Brand + model on one line, e.g. "FUJIFILM X-E5".
    var displayName: String { SupportedDevices.displayName(forCameraNamed: name) }
}

enum CameraScanner {
    static func match(
        advertisementData: [String: Any],
        peripheral: CBPeripheral,
        rssi: NSNumber
    ) -> DiscoveredCamera? {
        let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let serviceStrings = services.map(\.uuidString)

        guard let advert = FujiAdvert.parse(manufacturer: mfg, services: serviceStrings) else {
            return nil
        }

        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name ?? "FUJIFILM Camera"

        return pairingCandidate(advert, id: peripheral.identifier, name: name, rssi: rssi.intValue)
    }

    /// Mirror FujiAdvert.allowsPairingAttempt (internal to FujiKit). The file
    /// service alone and a standby key do not indicate pairing mode.
    static func pairingCandidate(_ advert: FujiAdvert, id: UUID, name: String, rssi: Int) -> DiscoveredCamera? {
        let variant: CameraVariant
        switch advert.kind {
        case .securePairing, .reconnect:
            variant = .secure
        case .basicPairing where advert.token?.count == 4:
            variant = .basic
        default:
            return nil
        }
        return DiscoveredCamera(
            id: id, name: name, fujifilmVariant: variant,
            token: variant == .basic ? advert.token : nil,
            serial: variant == .secure && !advert.tag.isEmpty ? Data(advert.tag.utf8) : nil,
            rssi: rssi
        )
    }
}
