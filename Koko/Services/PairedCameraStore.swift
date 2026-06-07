//
//  PairedCameraStore.swift
//  Koko
//
//  Lightweight UserDefaults-backed persistence for the paired camera and
//  the identity name we advertise to the camera.
//

import Foundation

enum PairedCameraStore {
    private static let cameraKey = "koko.pairedCamera"
    private static let identityKey = "koko.identityName"
    private static let speedKey = "koko.experimentalSpeed"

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

    // MARK: Identity name (shown on the camera's registered-device list)

    static var identityName: String {
        get { defaults.string(forKey: identityKey) ?? "Koko" }
        set { defaults.set(newValue, forKey: identityKey) }
    }

    // MARK: Experimental: write speed into the geotag pad bytes

    static var writesSpeed: Bool {
        get { defaults.bool(forKey: speedKey) }
        set { defaults.set(newValue, forKey: speedKey) }
    }
}
