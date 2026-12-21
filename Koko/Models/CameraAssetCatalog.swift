//
//  CameraAssetCatalog.swift
//  Koko
//
//  Resolves a paired camera to its bundled `.usdz` 3D model (if present),
//  falling back cleanly from exact model → normalized model code → brand generic
//  → nil (triggering the tailored vector hardware fallback stage).
//

import Foundation

/// Physical silhouette family used for the fallback hardware illustration
/// when a model-specific `.usdz` is not bundled yet.
enum CameraBodyStyle: Equatable, Sendable {
    /// Flat-top rangefinder style (e.g. Fujifilm X-E5, X100V, Sony α7C, ZV-1F).
    case rangefinder
    /// Centered EVF pentaprism hump ("军舰头", e.g. Sony α7 IV, Canon EOS R6 II, Fujifilm X-T5 / X-S20).
    case pentaprism
}

enum CameraAssetCatalog {
    /// Returns the best matching bundled `.usdz` URL for a paired camera,
    /// or `nil` when no 3D asset is bundled for this model/brand yet.
    static func usdzURL(for camera: PairedCamera) -> URL? {
        for candidate in candidateResourceNames(for: camera) {
            if let url = Bundle.main.url(forResource: candidate, withExtension: "usdz") {
                return url
            }
        }
        return nil
    }

    /// Infer whether a camera body has a flat-top rangefinder silhouette or a
    /// centered EVF pentaprism hump based on its model name and brand.
    static func bodyStyle(forCameraNamed name: String, brand: CameraBrand) -> CameraBodyStyle {
        let upper = name.uppercased()
        let rangefinderTokens = [
            "X-E", "XE", "X100", "X-PRO", "XPRO", "X-M", "XM",
            "7C", "A6", "ILCE-6", "ZV-", "NEX",
            "EOS M", "POWERSHOT", "G7", "G9", "G5",
        ]
        if rangefinderTokens.contains(where: { upper.contains($0) }) {
            return .rangefinder
        }

        let pentaprismTokens = [
            "X-T", "XT", "X-S", "XS", "X-H", "XH", "GFX",
            "ILCE-7", "ILCE-9", "ILCE-1", "A7", "Α7", "A9", "A1",
            "EOS R", "EOS 5", "EOS 6", "EOS 90",
        ]
        if pentaprismTokens.contains(where: { upper.contains($0) }) {
            return .pentaprism
        }

        return brand == .fujifilm ? .rangefinder : .pentaprism
    }

    static func bodyStyle(for camera: PairedCamera) -> CameraBodyStyle {
        bodyStyle(forCameraNamed: camera.name, brand: camera.brand)
    }

    static func bodyStyle(for camera: DiscoveredCamera) -> CameraBodyStyle {
        bodyStyle(forCameraNamed: camera.name, brand: camera.brand)
    }

    /// Ordered lookup keys so dropping e.g. `XE5.usdz`, `X-E5.usdz`,
    /// `FUJIFILM-X-E5.usdz`, or `Fujifilm.usdz` into the project just works.
    static func candidateResourceNames(for camera: PairedCamera) -> [String] {
        let rawModel = stripBrandPrefix(from: camera.name, brand: camera.brand)
        let compact = rawModel.replacingOccurrences(of: " ", with: "")
        let alnum = compact.replacingOccurrences(of: "-", with: "")
        let slug = rawModel
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "--", with: "-")

        var names: [String] = [
            "\(camera.brand.namePrefix)-\(slug)",
            slug,
            compact,
            alnum,
            "\(camera.brand.displayName)-Generic",
            camera.brand.displayName,
        ]
        // Deduplicate while preserving lookup priority.
        var seen = Set<String>()
        names = names.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        return names
    }

    /// Short model name without redundant brand prefix (e.g. "X-E5" instead of
    /// "FUJIFILM X-E5") so the brand wordmark and model code can pair cleanly.
    static func modelTitle(for camera: PairedCamera) -> String {
        let stripped = stripBrandPrefix(from: camera.name, brand: camera.brand)
        return stripped.isEmpty ? camera.name : stripped
    }

    private static func stripBrandPrefix(from name: String, brand: CameraBrand) -> String {
        var result = name.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in [brand.namePrefix, brand.displayName, "FUJIFILM", "SONY", "CANON"] {
            if result.uppercased().hasPrefix(prefix.uppercased() + " ") {
                result = String(result.dropFirst(prefix.count + 1))
                    .trimmingCharacters(in: .whitespaces)
            }
        }
        return result
    }
}
