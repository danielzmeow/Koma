//
//  SonyProtocol.swift
//  Koko
//
//  Sony Alpha / ZV BLE geotag protocol.
//
//  Translated from the `furble` project's Sony.cpp/.h reverse-engineering of
//  Sony's "Location Info. Link" Bluetooth interface. Unlike Fujifilm, Sony is
//  push-based: once the location service is allowed + enabled, the phone writes
//  a coordinate packet whenever it has a fresh fix.
//

import CoreBluetooth
import Foundation

enum SonyProtocol {
    /// Manufacturer "company id" in Sony advertisements.
    static let companyID: UInt16 = 0x012D
    /// Advertisement `type` marking a camera.
    static let cameraType: UInt16 = 0x0003

    /// `mode22` advertisement flag bits (furble Sony.h).
    enum AdvMode22 {
        static let pairingSupported: UInt8 = 1 << 7
        static let pairingEnabled: UInt8 = 1 << 6
        static let locationSupported: UInt8 = 1 << 5
        static let locationEnabled: UInt8 = 1 << 4
        static let remoteEnabled: UInt8 = 1 << 1
    }

    // MARK: Services & characteristics

    /// Location service `8000dd00-dd00-ffff-ffff-ffffffffffff`.
    static let geoService = CBUUID(string: "8000DD00-DD00-FFFF-FFFF-FFFFFFFFFFFF")
    /// Coordinate write target (`0xdd11`).
    static let geoUpdateCharacteristic = CBUUID(string: "0000DD11-0000-1000-8000-00805F9B34FB")
    /// "Allow location" toggle (`0xdd30`).
    static let geoAllowCharacteristic = CBUUID(string: "0000DD30-0000-1000-8000-00805F9B34FB")
    /// "Enable location" toggle (`0xdd31`).
    static let geoEnableCharacteristic = CBUUID(string: "0000DD31-0000-1000-8000-00805F9B34FB")

    static let locationAllow: UInt8 = 0x01
    static let locationEnable: UInt8 = 0x01

    // MARK: - Packet encoding

    /// Encode the 95-byte Sony location packet (big-endian fields).
    ///
    /// Mirrors furble's `sony_geo_t`: a fixed prefix, lat/lon scaled by 1e7,
    /// the UTC timestamp, a 65-byte zero pad, and a UTC-offset field. We follow
    /// furble in sending UTC time with a zero offset.
    static func geoPacket(
        latitude: Double,
        longitude: Double,
        date: Date
    ) -> Data {
        var data = Data(capacity: 95)
        data.append(contentsOf: [0x00, 0x5d, 0x08, 0x02, 0xfc, 0x03, 0x00, 0x00, 0x10, 0x10, 0x10])

        func appendInt32BE(_ value: Int32) {
            var be = value.bigEndian
            withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        }
        func appendUInt16BE(_ value: UInt16) {
            var be = value.bigEndian
            withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
        }

        appendInt32BE(Int32((latitude * 10_000_000).rounded()))
        appendInt32BE(Int32((longitude * 10_000_000).rounded()))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        appendUInt16BE(UInt16(c.year ?? 2000))
        data.append(UInt8(c.month ?? 1))
        data.append(UInt8(c.day ?? 1))
        data.append(UInt8(c.hour ?? 0))
        data.append(UInt8(c.minute ?? 0))
        data.append(UInt8(c.second ?? 0))

        data.append(contentsOf: [UInt8](repeating: 0, count: 65)) // zero0
        appendUInt16BE(0)                                          // UTC offset (minutes)
        data.append(contentsOf: [0, 0])                            // zero1

        return data
    }
}
