//
//  PairedCamera.swift
//  Koko
//
//  Persisted identity of a camera we have already paired with, so that
//  subsequent launches can reconnect automatically without any user action.
//

import Foundation

struct PairedCamera: Codable, Equatable, Sendable {
    /// CoreBluetooth peripheral identifier (stable per iOS device + camera pair).
    var identifier: UUID
    /// Human-readable name shown in the UI.
    var name: String
    /// Manufacturer family — selects which BLE driver to use.
    var brand: CameraBrand
    /// Fujifilm only: which handshake dialect this camera uses.
    var fujifilmVariant: CameraVariant?
    /// Fujifilm Basic only: the 4-byte pairing token captured from the advertisement.
    var token: Data?
    /// Fujifilm Secure only: the 5-byte serial captured from the advertisement (informational).
    var serial: Data?
    /// When this camera was first paired.
    var pairedAt: Date

    init(
        identifier: UUID,
        name: String,
        brand: CameraBrand,
        fujifilmVariant: CameraVariant? = nil,
        token: Data? = nil,
        serial: Data? = nil,
        pairedAt: Date = Date()
    ) {
        self.identifier = identifier
        self.name = name
        self.brand = brand
        self.fujifilmVariant = fujifilmVariant
        self.token = token
        self.serial = serial
        self.pairedAt = pairedAt
    }
}

extension PairedCamera {
    /// Brand + model on one line, e.g. "FUJIFILM X-S20".
    var displayName: String { brand.displayName(forCameraNamed: name) }

    /// Short connection descriptor for the UI, e.g. "Bluetooth · Secure".
    var connectionDescription: String {
        switch brand {
        case .fujifilm:
            return "Bluetooth · \(fujifilmVariant == .basic ? "Basic" : "Secure")"
        case .sony:
            return "Bluetooth · Sony"
        case .canon:
            return "Bluetooth · Canon"
        }
    }
}
