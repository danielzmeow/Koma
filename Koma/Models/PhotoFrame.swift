import CoreLocation
import FujiKit
import ImageIO
import Foundation

nonisolated struct PhotoMetadata: Sendable {
    var coordinate: CLLocationCoordinate2D?
    var focalLength: Double?
    var aperture: Double?
    var hour: Int?
    var readable = false

    init() {}

    init(url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return }
        readable = true
        if let exif = info[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            focalLength = exif[kCGImagePropertyExifFocalLength] as? Double
            aperture = exif[kCGImagePropertyExifFNumber] as? Double
            if let date = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                hour = Int(date.dropFirst(11).prefix(2))
            }
        }
        guard let gps = info[kCGImagePropertyGPSDictionary] as? [CFString: Any],
              let lat = gps[kCGImagePropertyGPSLatitude] as? Double,
              let lon = gps[kCGImagePropertyGPSLongitude] as? Double,
              let ns = gps[kCGImagePropertyGPSLatitudeRef] as? String, ["N", "S"].contains(ns),
              let ew = gps[kCGImagePropertyGPSLongitudeRef] as? String, ["E", "W"].contains(ew) else { return }
        let point = CLLocationCoordinate2D(latitude: ns == "S" ? -abs(lat) : abs(lat),
                                           longitude: ew == "W" ? -abs(lon) : abs(lon))
        if CLLocationCoordinate2DIsValid(point) { coordinate = point }
    }
}

/// Pair only one RAW and one rendered still. Ambiguous bursts stay separate.
struct PhotoFrame<File: Identifiable>: Identifiable {
    let primary: File
    let raw: File?
    var id: File.ID { primary.id }

    static func group(_ files: [File], kind: (File) -> ImportFileKind,
                      key: (File) -> String) -> [Self] {
        let groups = Dictionary(grouping: files, by: key)
        return files.compactMap { file in
            if let pair = groups[key(file)], pair.count == 2,
               let raw = pair.first(where: { kind($0) == .raw }),
               let still = pair.first(where: { kind($0) == .jpeg || kind($0) == .heif }) {
                return file.id == still.id ? Self(primary: still, raw: raw) : nil
            }
            return Self(primary: file, raw: nil)
        }
    }
}

typealias LocalFrame = PhotoFrame<ImportedPhoto>

extension PhotoFrame where File == ImportedPhoto {
    var point: CLLocationCoordinate2D? { primary.metadata.coordinate ?? raw?.metadata.coordinate }
    var film: String? { primary.filmSimulationLabel ?? raw?.filmSimulationLabel }
    var capture: CaptureTime? { primary.exif?.captured ?? raw?.exif?.captured }
    var hour: Int? { capture?.hour ?? primary.metadata.hour }
}
