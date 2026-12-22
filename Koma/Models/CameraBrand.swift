//
//  CameraBrand.swift
//  Koma
//
//  Supported Fujifilm X & GFX camera catalog.
//

import Foundation

/// One camera series entry shown in Settings → Supported Cameras.
struct SupportedCameraSeries: Identifiable, Sendable {
    let family: String
    let models: [String]
    let note: String

    var id: String { family }
}

/// Catalog of Fujifilm X & GFX bodies supported by Koma.
enum SupportedDevices {
    static let all: [SupportedCameraSeries] = [
        SupportedCameraSeries(
            family: String(localized: "X Series"),
            models: [
                "X100VI", "X100V", "X-E5", "X-E4",
                "X-T5", "X-T50", "X-T4", "X-T3",
                "X-S20", "X-S10", "X-M5",
                "X-H2", "X-H2S", "X-H1",
                "X-Pro3", "X-T30 II", "X-T200",
            ],
            note: String(localized: "Live BLE GPS geotagging, Wi-Fi photo transfer via BLE wake, BLE settings backup, and USB-C recipe & RAW tools (model/firmware dependent).")
        ),
        SupportedCameraSeries(
            family: String(localized: "GFX Series"),
            models: [
                "GFX100 II", "GFX100S II", "GFX100S",
                "GFX100RF", "GFX50S II",
            ],
            note: String(localized: "Supports BLE geotagging and read-only camera inspection; Wi-Fi & USB-C tools follow Fujifilm's shared X/GFX protocols.")
        ),
    ]

    static func displayName(forCameraNamed name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return String(localized: "FUJIFILM Camera") }
        if trimmed.uppercased().hasPrefix("FUJIFILM") { return trimmed }
        return "FUJIFILM \(trimmed)"
    }
}
