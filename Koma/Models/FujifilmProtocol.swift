import Foundation
import FujiKit

/// Keep the original Codable values for saved Koko/Koma cameras. Advertisements
/// are hints only. The discovered GATT table determines the registration mode.
enum CameraVariant: String, Codable, Sendable {
    case secure, basic
}

enum FujifilmProtocol {
    /// Both transports must identify the same client. FujiKit bounds BLE names
    /// to 30 UTF-8 bytes including NUL. PTP/IP allows 26 UTF-16 units plus NUL.
    static func clientName(_ name: String) -> String {
        var result = String(decoding: FujiBLE.encodeClientName(name).dropLast(), as: UTF8.self)
        result = String(result.prefix { $0 != "\0" })
        while result.utf16.count > 26 { result.removeLast() }
        return result.isEmpty ? "Koma" : result
    }

    // Koko's ten-second polling preference and camera request signal.
    static let geotagInterval = PTPPack.u16(10)
    static let geotagRequested = Data([0x01, 0x00])
}
