//
//  CameraBrand.swift
//  Koko
//
//  The camera makes Koko knows how to feed GPS to. Each brand speaks its own
//  BLE geotag dialect (see the per-brand drivers in Services/Drivers) but they
//  all share the same high-level flow: pair once, then stream coordinates.
//
//  The supported-device catalog below also powers the "Supported Cameras"
//  list in Settings, so it is the single source of truth for what works.
//

import Foundation

/// A camera manufacturer family Koko can geotag.
enum CameraBrand: String, Codable, Sendable, CaseIterable, Identifiable {
    case fujifilm
    case sony
    case canon

    var id: String { rawValue }

    /// Human-readable brand, e.g. "Fujifilm".
    var displayName: String {
        switch self {
        case .fujifilm: return "Fujifilm"
        case .sony: return "Sony"
        case .canon: return "Canon"
        }
    }

    /// All-caps prefix the camera advertises itself with, e.g. "FUJIFILM X-S20".
    var namePrefix: String {
        switch self {
        case .fujifilm: return "FUJIFILM"
        case .sony: return "SONY"
        case .canon: return "Canon"
        }
    }

    /// SF Symbol used to represent the brand in lists.
    var symbolName: String {
        switch self {
        case .fujifilm, .canon: return "camera"
        case .sony: return "camera.aperture"
        }
    }

    /// Compose a display name, prefixing the brand unless the camera's
    /// advertised name already carries it (e.g. "Canon EOS R6").
    func displayName(forCameraNamed name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "\(namePrefix) Camera" }
        let upper = trimmed.uppercased()
        if upper.hasPrefix(namePrefix.uppercased()) { return trimmed }
        // Some brands embed their name differently (e.g. "ILCE-7M4" for Sony);
        // only prefix when it clearly isn't already branded.
        if upper.hasPrefix("FUJIFILM") || upper.hasPrefix("SONY") || upper.hasPrefix("CANON") {
            return trimmed
        }
        return "\(namePrefix) \(trimmed)"
    }
}

/// One entry in the supported-camera catalog shown in Settings.
struct SupportedCamera: Identifiable, Sendable {
    let brand: CameraBrand
    /// Family / series description, e.g. "X & GFX series".
    let family: String
    /// Representative confirmed-working models.
    let models: [String]
    /// Short note on how geotagging behaves for this brand.
    let note: String

    var id: String { "\(brand.rawValue)-\(family)" }
}

/// The catalog of cameras Koko can geotag, grouped by brand.
///
/// Models are drawn from the `furble` project's confirmed-working list. Any
/// camera in the same family that exposes Bluetooth location tagging to a
/// companion app should also work.
enum SupportedDevices {
    static let all: [SupportedCamera] = [
        SupportedCamera(
            brand: .fujifilm,
            family: "X & GFX series",
            models: [
                "X-S10", "X-S20", "X-T3", "X-T4", "X-T5", "X-E4", "X-E5",
                "X-H1", "X-H2S", "X100V", "X-T200",
                "GFX100 II", "GFX100S", "GFX100RF", "GFX50S II",
            ],
            note: "The camera requests a fix over BLE; Koko answers continuously so every shot is tagged."
        ),
        SupportedCamera(
            brand: .sony,
            family: "Alpha & ZV series",
            models: ["ZV-1F", "ZV-E10", "α7 IV", "α7C", "α6700"],
            note: "Enable “Location Info. Link” on the camera; Koko streams coordinates while connected."
        ),
        SupportedCamera(
            brand: .canon,
            family: "EOS & PowerShot (smart device mode)",
            models: ["EOS R6 Mark II", "EOS RP", "EOS M6", "PowerShot G9 X Mark II"],
            note: "Confirm the pairing prompt on the camera, then Koko pushes GPS via Camera Connect's protocol."
        ),
    ]
}
