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
    /// Which handshake dialect this camera uses.
    var variant: CameraVariant
    /// Basic cameras: the 4-byte pairing token captured from the advertisement.
    var token: Data?
    /// Secure cameras: the 5-byte serial captured from the advertisement (informational).
    var serial: Data?
    /// When this camera was first paired.
    var pairedAt: Date

    init(
        identifier: UUID,
        name: String,
        variant: CameraVariant,
        token: Data? = nil,
        serial: Data? = nil,
        pairedAt: Date = Date()
    ) {
        self.identifier = identifier
        self.name = name
        self.variant = variant
        self.token = token
        self.serial = serial
        self.pairedAt = pairedAt
    }
}

extension PairedCamera {
    /// Brand + model on one line, e.g. "FUJIFILM X-S20".
    var displayName: String { Self.displayName(for: name) }

    /// Prefix the official all-caps brand unless the name already carries it.
    static func displayName(for name: String) -> String {
        guard !name.isEmpty else { return "FUJIFILM Camera" }
        return name.uppercased().hasPrefix("FUJIFILM") ? name : "FUJIFILM \(name)"
    }
}
