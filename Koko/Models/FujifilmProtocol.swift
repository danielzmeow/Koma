//
//  FujifilmProtocol.swift
//  Koko
//
//  Fujifilm BLE geotag protocol definitions.
//
//  All UUIDs were cross-verified against the official FUJIFILM XApp 2.7.5
//  binary and the open-source `furble` reverse-engineering project.
//  See PLAN.md for the full protocol reference.
//

import CoreBluetooth
import Foundation

/// Which BLE dialect a Fujifilm camera speaks.
enum CameraVariant: String, Codable, Sendable {
    /// Newer firmware (circa 2025-07+) requiring BLE bonding. Default for modern bodies (X-S20 etc.).
    case secure
    /// Older unsecured firmware identified by a 4-byte pairing token.
    case basic
}

/// Static protocol constants: manufacturer id, UUIDs, and packet encoding.
enum FujifilmProtocol {
    /// Manufacturer "company id" advertised by every Fujifilm camera (Microchip).
    static let companyID: UInt16 = 0x04D8

    /// Geotag sync interval requested from Secure cameras, in seconds.
    static let geotagSyncIntervalSeconds: UInt16 = 10

    // MARK: Shared UUIDs (Fujifilm.h)

    enum Shared {
        static let pairService = CBUUID(string: "91F1DE68-DFF6-466E-8B65-FF13B0F16FB8")
        static let pairTokenCharacteristic = CBUUID(string: "ABA356EB-9633-4E60-B73F-F52516DBD671")
        static let identityCharacteristic = CBUUID(string: "85B9163E-62D1-49FF-A6F5-054B4630D4A1")

        static let configService = CBUUID(string: "4C0020FE-F3B6-40DE-ACC9-77D129067B14")
        static let indicator1 = CBUUID(string: "A68E3F66-0FCC-4395-8D4C-AA980B5877FA")
        static let indicator2 = CBUUID(string: "BD17BA04-B76B-4892-A545-B73BA1F74DAE")
        static let notify1 = CBUUID(string: "F9150137-5D40-4801-A8DC-F7FC5B01DA50")
        static let indicator3 = CBUUID(string: "049EC406-EF75-4205-A390-08FE209C51F0")

        static let geotagUpdate = CBUUID(string: "AD06C7B7-F41A-46F4-A29A-712055319122")
        static let geotagService = CBUUID(string: "3B46EC2B-48BA-41FD-B1B8-ED860B60D22B")
        static let geotagCharacteristic = CBUUID(string: "0F36EC14-29E5-411A-A1B6-64EE8383F090")

        static let shutterCharacteristic = CBUUID(string: "7FCF49C6-4FF0-4777-A03D-1A79166AF7A8")
    }

    // MARK: Secure UUIDs (FujifilmSecure.h)

    enum Secure {
        static let advertisedService = CBUUID(string: "A9D2B304-E8D6-4902-8336-352B772D7597")
        static let primaryService = CBUUID(string: "731893F9-744E-4899-B7E3-174106FF2B82")
        static let pairService = CBUUID(string: "123D8F06-62A1-4935-9322-833C531EE225")
        static let statusCharacteristic = CBUUID(string: "F557D96B-8284-4667-8793-B971C1DECA2A")
        static let shutterService = CBUUID(string: "6514EB81-4E8F-458D-AA2A-E691336CDFAC")
        static let notxService = CBUUID(string: "4E941240-D01D-46B9-A5EA-67636806830B")
        static let geotagSyncIntervalCharacteristic = CBUUID(string: "C95D91AE-B247-4D6D-8661-7DD5D6A0F85B")
        static let not3Service = CBUUID(string: "804DAA8E-FFEB-4AB3-8E75-6EDD7303208D")
        static let not3Characteristic = CBUUID(string: "7170FD5A-56D9-4C19-B043-7A7047D8E1A0")
    }

    // MARK: Basic UUIDs (FujifilmBasic.h)

    enum Basic {
        static let advertisedService = CBUUID(string: "AF854C2E-B214-458E-97E2-912C4ECF2CB8")
        static let xappService = CBUUID(string: "117C4142-EDD4-4C77-8696-DD18EEBB770A")
        static let shutterService = CBUUID(string: "6514EB81-4E8F-458D-AA2A-E691336CDFAC")
        /// Advertisement `type` byte that marks a token-pairing camera.
        static let advTypeToken: UInt8 = 0x02
    }

    /// Control payloads seen on subscribed characteristics.
    enum Signal {
        /// Notify1 payload telling us the camera finished configuring.
        static let configured: [UInt8] = [0x02, 0x00]
        /// GeotagUpdate payload requesting a fresh coordinate.
        static let geotagRequested: [UInt8] = [0x01, 0x00]
    }

    // MARK: - Packet encoding

    /// Encode a 23-byte little-endian geotag packet (WGS-84, UTC time).
    ///
    /// - Parameters:
    ///   - latitude: WGS-84 latitude in degrees (no GCJ-02 offset!).
    ///   - longitude: WGS-84 longitude in degrees.
    ///   - altitude: Altitude in metres.
    ///   - date: Timestamp; encoded in UTC.
    ///   - speed: Optional speed (m/s) experimentally written into the 4 pad bytes.
    static func geotagPacket(
        latitude: Double,
        longitude: Double,
        altitude: Double,
        date: Date,
        speed: Double? = nil
    ) -> Data {
        var data = Data(capacity: 23)

        func appendInt32LE(_ value: Int32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        appendInt32LE(scaledCoordinate(latitude))
        appendInt32LE(scaledCoordinate(longitude))
        appendInt32LE(Int32(altitude.rounded().clamped(to: Double(Int32.min)...Double(Int32.max))))

        // pad[4] — optionally carry speed for cameras that read it.
        if let speed, speed >= 0 {
            var speedLE = Int32(speed.rounded()).littleEndian
            withUnsafeBytes(of: &speedLE) { data.append(contentsOf: $0) }
        } else {
            data.append(contentsOf: [0, 0, 0, 0])
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)

        var yearLE = UInt16(c.year ?? 2000).littleEndian
        withUnsafeBytes(of: &yearLE) { data.append(contentsOf: $0) }
        data.append(UInt8(c.month ?? 1))
        data.append(UInt8(c.day ?? 1))
        data.append(UInt8(c.hour ?? 0))
        data.append(UInt8(c.minute ?? 0))
        data.append(UInt8(c.second ?? 0))

        return data
    }

    /// Encode the Secure geotag sync interval characteristic value (uint16 LE).
    static var geotagSyncIntervalPayload: Data {
        var le = geotagSyncIntervalSeconds.littleEndian
        return withUnsafeBytes(of: &le) { Data($0) }
    }

    private static func scaledCoordinate(_ degrees: Double) -> Int32 {
        let scaled = (degrees * 10_000_000).rounded()
        return Int32(scaled.clamped(to: Double(Int32.min)...Double(Int32.max)))
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
