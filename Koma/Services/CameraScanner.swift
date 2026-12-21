//
//  CameraScanner.swift
//  Koma
//
//  Parses Fujifilm BLE advertisements into a `DiscoveredCamera`, using
//  FujiKit's advert parser plus fallback matching for Secure / Basic bodies.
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

        let variant: CameraVariant = advert.profile == .basic ? .basic : .secure
        var serial: Data?
        if variant == .secure, let mfg, mfg.count >= 8 {
            serial = mfg.subdata(in: 3 ..< 8)
        }

        return DiscoveredCamera(
            id: peripheral.identifier,
            name: name,
            fujifilmVariant: variant,
            token: advert.token,
            serial: serial,
            rssi: rssi.intValue
        )
    }
}
