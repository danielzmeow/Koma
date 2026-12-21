//
//  PairedCameraStore.swift
//  Koma
//
//  Lightweight UserDefaults-backed persistence for the paired camera,
//  client identity name, and Koma preferences.
//

import Foundation

enum PairedCameraStore {
    private static let cameraKey = "koma.pairedCamera"
    private static let identityKey = "koma.identityName"
    private static let speedKey = "koma.experimentalSpeed"
    private static let backgroundActiveKey = "koma.backgroundActive"
    private static let askedAlwaysKey = "koma.hasAskedAlways"
    private static let autoSaveToPhotosKey = "koma.autoSaveToPhotos"

    private static let defaults = UserDefaults.standard

    // MARK: Paired camera

    static func load() -> PairedCamera? {
        guard let data = defaults.data(forKey: cameraKey) else { return nil }
        return try? JSONDecoder().decode(PairedCamera.self, from: data)
    }

    static func save(_ camera: PairedCamera) {
        guard let data = try? JSONEncoder().encode(camera) else { return }
        defaults.set(data, forKey: cameraKey)
    }

    static func clear() {
        defaults.removeObject(forKey: cameraKey)
    }

    // MARK: Identity name (shown on the camera's registered-device list & PTP/IP init)

    static var identityName: String {
        get { defaults.string(forKey: identityKey) ?? "Koma" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(trimmed.isEmpty ? "Koma" : trimmed, forKey: identityKey)
        }
    }

    // MARK: Background activity (master on/off switch)

    static var backgroundActive: Bool {
        get { defaults.object(forKey: backgroundActiveKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: backgroundActiveKey) }
    }

    static var hasAskedAlways: Bool {
        get { defaults.bool(forKey: askedAlwaysKey) }
        set { defaults.set(newValue, forKey: askedAlwaysKey) }
    }

    // MARK: Transfer preference

    /// Whether downloaded JPEGs/videos are also saved to the iOS Photos library.
    static var autoSaveToPhotos: Bool {
        get { defaults.object(forKey: autoSaveToPhotosKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: autoSaveToPhotosKey) }
    }

    // MARK: Experimental: write speed into the geotag pad bytes

    static var writesSpeed: Bool {
        get { defaults.bool(forKey: speedKey) }
        set { defaults.set(newValue, forKey: speedKey) }
    }
}
