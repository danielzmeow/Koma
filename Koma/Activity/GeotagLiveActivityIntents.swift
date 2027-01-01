//
//  GeotagLiveActivityIntents.swift
//  Koma
//
//  Interactive AppIntents for the Live Activity.
//  Compiled into both the Koma app target and the KomaLiveActivityExtension target.
//

import AppIntents
import Foundation

public enum GeotagIntentBridge {
    @MainActor public static var toggleHandler: (@MainActor () async -> Void)?
}

public struct ToggleGeotagIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Pause or Resume Geotagging"
    public static var description = IntentDescription(
        "Pauses or resumes Koma Bluetooth camera connection and GPS geotagging."
    )
    public static var openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        if let handler = await MainActor.run(body: { GeotagIntentBridge.toggleHandler }) {
            await handler()
        }
        return .result()
    }
}
