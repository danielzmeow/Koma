//
//  GeotagLiveActivityIntents.swift
//  Koko
//
//  Interactive AppIntents for the Live Activity (iOS 17+).
//  Compiled into both the Koko app target and the KokoLiveActivityExtension target;
//  at runtime iOS executes LiveActivityIntent.perform() inside the main app process.
//

import AppIntents
import Foundation

/// Runtime hook populated by `AppModel` in the main app process.
/// Keeping the bridge decoupled avoids importing `AppModel` into the widget extension.
public enum GeotagIntentBridge {
    @MainActor public static var toggleHandler: (() -> Void)?
}

@available(iOS 17.0, *)
public struct ToggleGeotagIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Pause or Resume Geotagging"
    public static var description = IntentDescription(
        "Pauses or resumes Koko Bluetooth camera connection and GPS geotagging."
    )
    public static var openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        await MainActor.run {
            GeotagIntentBridge.toggleHandler?()
        }
        return .result()
    }
}
