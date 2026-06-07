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
    private static let clientUUIDKey = "koko.clientUUID128"
    private static let backgroundActiveKey = "koko.backgroundActive"
    private static let askedAlwaysKey = "koko.hasAskedAlways"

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

    // MARK: Background activity (master on/off switch)

    /// Whether Koko should maintain the camera connection + location in the
    /// background. Defaults to on; turning it off stands the app fully down.
    static var backgroundActive: Bool {
        get { defaults.object(forKey: backgroundActiveKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: backgroundActiveKey) }
    }

    /// Whether we've already fired the one-shot "upgrade to Always" prompt.
    static var hasAskedAlways: Bool {
        get { defaults.bool(forKey: askedAlwaysKey) }
        set { defaults.set(newValue, forKey: askedAlwaysKey) }
    }

    // MARK: Canon client UUID (stable 16-byte identity for just-works pairing)

    static var clientUUID128: Data {
        if let existing = defaults.data(forKey: clientUUIDKey), existing.count == 16 {
            return existing
        }
        var uuid = UUID().uuid
        let data = withUnsafeBytes(of: &uuid) { Data($0) }
        defaults.set(data, forKey: clientUUIDKey)
        return data
    }

    // MARK: Experimental: write speed into the geotag pad bytes

    static var writesSpeed: Bool {
        get { defaults.bool(forKey: speedKey) }
        set { defaults.set(newValue, forKey: speedKey) }
    }
}
