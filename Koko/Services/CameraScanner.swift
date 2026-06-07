//
//  CameraScanner.swift
//  Koko
//
//  Turns a BLE advertisement into a `DiscoveredCamera` by trying each brand's
//  matcher in turn. Keeping all matchers here means the pairing scan stays
//  brand-agnostic — the service just asks "is this advertisement a camera?".
//

import CoreBluetooth
import Foundation

/// A camera discovered during a pairing scan.
struct DiscoveredCamera: Identifiable, Equatable {
    let id: UUID
    let name: String
    let brand: CameraBrand
    let fujifilmVariant: CameraVariant?
    let token: Data?
    let serial: Data?
    let rssi: Int

    /// Brand + model on one line, e.g. "FUJIFILM X-S20".
    var displayName: String { brand.displayName(forCameraNamed: name) }
}

enum CameraScanner {
    /// Identify a camera advertisement, or return nil if it isn't one we support.
    static func match(
        advertisementData: [String: Any],
        peripheral: CBPeripheral,
        rssi: NSNumber
    ) -> DiscoveredCamera? {
        matchFujifilm(advertisementData, peripheral, rssi)
            ?? matchSony(advertisementData, peripheral, rssi)
            ?? matchCanon(advertisementData, peripheral, rssi)
    }

    // MARK: Fujifilm

    private static func matchFujifilm(
        _ advertisementData: [String: Any],
        _ peripheral: CBPeripheral,
        _ rssi: NSNumber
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
            variant = .secure // Unknown Fujifilm payload — default to Secure.
        }

        return DiscoveredCamera(
            id: peripheral.identifier, name: name, brand: .fujifilm,
            fujifilmVariant: variant, token: token, serial: serial, rssi: rssi.intValue
        )
    }

    // MARK: Sony

    private static func matchSony(
        _ advertisementData: [String: Any],
        _ peripheral: CBPeripheral,
        _ rssi: NSNumber
    ) -> DiscoveredCamera? {
        guard let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
              mfg.count >= 10 else { return nil }
        let companyID = UInt16(mfg[0]) | (UInt16(mfg[1]) << 8)
        let type = UInt16(mfg[2]) | (UInt16(mfg[3]) << 8)
        guard companyID == SonyProtocol.companyID, type == SonyProtocol.cameraType else { return nil }

        // mode22 lives at offset 9 in the Sony advertisement payload.
        let mode22 = mfg[9]
        let required = SonyProtocol.AdvMode22.pairingSupported | SonyProtocol.AdvMode22.pairingEnabled
        guard (mode22 & required) == required else { return nil }

        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name ?? "Sony Camera"
        return DiscoveredCamera(
            id: peripheral.identifier, name: name, brand: .sony,
            fujifilmVariant: nil, token: nil, serial: nil, rssi: rssi.intValue
        )
    }

    // MARK: Canon

    private static func matchCanon(
        _ advertisementData: [String: Any],
        _ peripheral: CBPeripheral,
        _ rssi: NSNumber
    ) -> DiscoveredCamera? {
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        guard services.contains(CanonProtocol.primaryService) else { return nil }

        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name ?? "Canon Camera"
        return DiscoveredCamera(
            id: peripheral.identifier, name: name, brand: .canon,
            fujifilmVariant: nil, token: nil, serial: nil, rssi: rssi.intValue
        )
    }
}
