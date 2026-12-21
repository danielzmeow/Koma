//
//  CameraAssetCatalog.swift
//  Koma
//
//  Resolves a paired Fujifilm camera to its bundled `.usdz` 3D model (if present),
//  falling back cleanly to the matched rangefinder or pentaprism vector stage.
//

import Foundation

/// Physical silhouette family used for the fallback hardware illustration
/// when a model-specific `.usdz` is not bundled yet.
enum CameraBodyStyle: Equatable, Sendable {
    /// Flat-top rangefinder style (e.g. X-E5, X100VI, X-Pro3, X-M5, GFX100RF).
    case rangefinder
    /// Centered EVF pentaprism hump ("军舰头", e.g. X-T5, X-S20, X-H2S, GFX100 II).
    case pentaprism
}

enum CameraAssetCatalog {
    static func usdzURL(for camera: PairedCamera) -> URL? {
        for candidate in candidateResourceNames(for: camera) {
            if let url = Bundle.main.url(forResource: candidate, withExtension: "usdz") {
                return url
            }
        }
        return nil
    }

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

    static func candidateResourceNames(for camera: PairedCamera) -> [String] {
        let rawModel = stripBrandPrefix(from: camera.name)
        let compact = rawModel.replacingOccurrences(of: " ", with: "")
        let alnum = compact.replacingOccurrences(of: "-", with: "")
        let slug = rawModel
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "--", with: "-")

        var names: [String] = [
            "FUJIFILM-\(slug)",
            slug,
            compact,
            alnum,
            "Fujifilm-Generic",
            "Fujifilm",
        ]
        var seen = Set<String>()
        names = names.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        return names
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
