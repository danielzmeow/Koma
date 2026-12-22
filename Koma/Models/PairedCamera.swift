//
//  PairedCamera.swift
//  Koma
//
//  Persisted identity of the paired Fujifilm camera so subsequent launches
//  reconnect automatically without any user action.
//

import Foundation

struct PairedCamera: Codable, Equatable, Sendable {
    /// CoreBluetooth peripheral identifier (stable per iOS device + camera pair).
    var identifier: UUID
    /// Human-readable name shown in the UI.
    var name: String
    /// Which BLE handshake dialect this camera uses (Secure 1.30+ vs Basic).
    var fujifilmVariant: CameraVariant
    /// Basic firmware only: the 4-byte pairing token captured from the advertisement.
    var token: Data?
    /// Secure firmware only: the 5-byte serial captured from the advertisement (informational).
    var serial: Data?
    /// When this camera was first paired.
    var pairedAt: Date

    init(
        identifier: UUID,
        name: String,
        fujifilmVariant: CameraVariant = .secure,
        token: Data? = nil,
        serial: Data? = nil,
        pairedAt: Date = Date()
    ) {
        self.identifier = identifier
        self.name = name
        self.fujifilmVariant = fujifilmVariant
        self.token = token
        self.serial = serial
        self.pairedAt = pairedAt
    }

    /// Back-compatible decoding if older records omitted `fujifilmVariant`.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        identifier = try c.decode(UUID.self, forKey: .identifier)
        name = try c.decode(String.self, forKey: .name)
        fujifilmVariant = try c.decodeIfPresent(CameraVariant.self, forKey: .fujifilmVariant) ?? .secure
        token = try c.decodeIfPresent(Data.self, forKey: .token)
        serial = try c.decodeIfPresent(Data.self, forKey: .serial)
        pairedAt = try c.decodeIfPresent(Date.self, forKey: .pairedAt) ?? Date()
    }
}

extension PairedCamera {
    /// Brand + model on one line, e.g. "FUJIFILM X-E5".
    var displayName: String { SupportedDevices.displayName(forCameraNamed: name) }

    /// Short connection descriptor for the UI, e.g. "Bluetooth · Secure".
    var connectionDescription: String {
        fujifilmVariant == .basic
            ? String(localized: "Bluetooth · Basic")
            : String(localized: "Bluetooth · Secure")
    }
}
