//
//  CameraAssetCatalog.swift
//  Koko
//
//  Resolves a paired camera to its bundled `.usdz` 3D model (if present),
//  falling back cleanly from exact model → normalized model code → brand generic
//  → nil (triggering the tailored vector hardware fallback stage).
//

import Foundation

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
