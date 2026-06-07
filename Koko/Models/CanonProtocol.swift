//
//  CanonProtocol.swift
//  Koko
//
//  Canon EOS / PowerShot "smart device" BLE geotag protocol.
//
//  Translated from the `furble` project's CanonEOSSmart.cpp/.h, which mirrors
//  Canon Camera Connect's pairing + location flow. Canon uses just-works BLE
//  bonding: the user confirms the pairing prompt on the camera body, after
//  which the phone pushes coordinate packets.
//

import CoreBluetooth
import Foundation

enum CanonProtocol {
    // Canon's 128-bit UUIDs share the base `xxxxxxxx-0000-1000-0000-D8492FFFA821`.
    private static func uuid(_ short: String) -> CBUUID {
        CBUUID(string: "\(short)-0000-1000-0000-D8492FFFA821")
    }

    // MARK: Primary (identity / pairing) service
    static let primaryService = uuid("00010000")
    /// Name characteristic (`0xf108`); also indicates the pairing result.
    static let nameCharacteristic = uuid("00010006")
    /// Identity characteristic (`0xf104`).
    static let identityCharacteristic = uuid("0001000A")

    // MARK: Mode service
    static let modeService = uuid("00030000")
    /// Mode characteristic (`0xf307`).
    static let modeCharacteristic = uuid("00030010")

    // MARK: Location service
    static let geoService = uuid("00040000")
    /// Location write target (`0xf402`).
    static let geoCharacteristic = uuid("00040002")
    /// Location indication (`0xf403`): camera requests / acknowledges geotagging.
    static let geoIndication = uuid("00040003")

    // MARK: Constants

    static let pairAccept: UInt8 = 0x02
    static let pairReject: UInt8 = 0x03
    static let modeShoot: UInt8 = 0x02

    static let geoRequest: UInt8 = 0x03
    static let geoSuccess: UInt8 = 0x02
    static let geoEnable: [UInt8] = [0x01]

    /// Prefix a payload with a one-byte opcode (furble's `writePrefix`).
    static func prefixed(_ prefix: UInt8, _ payload: Data) -> Data {
        var data = Data([prefix])
        data.append(payload)
        return data
    }

    // MARK: - Packet encoding

    /// Encode the 20-byte Canon location packet (`canon_geo_t`).
    ///
    /// Coordinates and elevation are sent as their absolute value plus a
    /// direction/sign byte; floats are little-endian. The timestamp is UTC
    /// seconds since the Unix epoch.
    static func geoPacket(
        latitude: Double,
        longitude: Double,
        altitude: Double,
        date: Date
    ) -> Data {
        var data = Data(capacity: 20)

        func appendFloatLE(_ value: Float) {
            var le = value.bitPattern.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendUInt32LE(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        data.append(0x04)                                          // header
        data.append(latitude < 0 ? UInt8(ascii: "S") : UInt8(ascii: "N"))
        appendFloatLE(Float(abs(latitude)))
        data.append(longitude < 0 ? UInt8(ascii: "W") : UInt8(ascii: "E"))
        appendFloatLE(Float(abs(longitude)))
        data.append(altitude < 0 ? UInt8(ascii: "-") : UInt8(ascii: "+"))
        appendFloatLE(Float(abs(altitude)))
        appendUInt32LE(UInt32(max(0, date.timeIntervalSince1970)))

        return data
    }
}
