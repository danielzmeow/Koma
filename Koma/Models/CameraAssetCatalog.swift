import Foundation

enum CameraBodyStyle: Equatable, Sendable {
    /// Flat-top rangefinder style (e.g. X-E5, X100VI, X-Pro3, X-M5, GFX100RF).
    case rangefinder
    /// Centered EVF pentaprism hump ("军舰头", e.g. X-T5, X-S20, X-H2S, GFX100 II).
    case pentaprism
}

enum CameraAssetCatalog {
    static func bodyStyle(forCameraNamed name: String) -> CameraBodyStyle {
        let upper = name.uppercased()
        let rangefinderTokens = [
            "X-E", "XE", "X100", "X-PRO", "XPRO", "X-M", "XM", "GFX100RF", "GFX50R",
        ]
        if rangefinderTokens.contains(where: { upper.contains($0) }) {
            return .rangefinder
        }

        let pentaprismTokens = [
            "X-T", "XT", "X-S", "XS", "X-H", "XH", "GFX",
        ]
        if pentaprismTokens.contains(where: { upper.contains($0) }) {
            return .pentaprism
        }

        return .rangefinder
    }

    static func bodyStyle(for camera: PairedCamera) -> CameraBodyStyle {
        bodyStyle(forCameraNamed: camera.name)
    }

    static func bodyStyle(for camera: DiscoveredCamera) -> CameraBodyStyle {
        bodyStyle(forCameraNamed: camera.name)
    }

    static func modelTitle(for camera: PairedCamera) -> String {
        let stripped = stripBrandPrefix(from: camera.name)
        return stripped.isEmpty ? camera.name : stripped
    }

    static func modelTitle(forCameraNamed name: String) -> String {
        let stripped = stripBrandPrefix(from: name)
        return stripped.isEmpty ? name : stripped
    }

    private static func stripBrandPrefix(from name: String) -> String {
        var result = name.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["FUJIFILM", "Fujifilm"] {
            if result.uppercased().hasPrefix(prefix.uppercased() + " ") {
                result = String(result.dropFirst(prefix.count + 1))
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return result
    }
}
