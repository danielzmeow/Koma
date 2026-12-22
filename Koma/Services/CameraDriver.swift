import CoreLocation
import Foundation
import FujiKit

/// Koko's driver boundary. Only the central owns CoreBluetooth objects.
@MainActor
protocol DriverHost: AnyObject {
    var currentLocation: CLLocation? { get }
    var writesSpeed: Bool { get }
    func driverDidSendGeotag(_ coordinate: CLLocationCoordinate2D)
    func driverLog(_ message: String)
}

/// One successful registration, never rebound to a new peripheral. Gallery and
/// Studio get only these two operations, not raw write access or another central.
@MainActor
final class RegisteredCamera {
    let clientName: String
    let variant: CameraVariant
    let supportsGeotag: Bool
    private let gatt: ReadOnlyGATT
    private var busy = false

    private init(_ gatt: ReadOnlyGATT, registration: FujiBLEFlows.Registration, supportsGeotag: Bool) {
        self.gatt = gatt
        clientName = registration.clientName
        variant = registration.mode == "basic" ? .basic : .secure
        self.supportsGeotag = supportsGeotag
    }

    static func register(_ link: any GATTClient, name: String, token: Data?) async throws -> RegisteredCamera {
        let guarded = ReadOnlyGATT(link)
        let registration = try await FujiBLEFlows.register(
            guarded, clientName: FujifilmProtocol.clientName(name), token: token
        )
        try Task.checkCancellation()
        let hasFix = await link.has(FujiBLE.locationFix)
        let capacity = await link.maximumWriteLength
        let canTag = hasFix && registration.subscribed.contains(FujiBLE.locationRequest)
            && (capacity ?? Int.max) >= 23
        guard await link.isLinkUp else { throw FujiBLEError.disconnected("during registration") }
        return RegisteredCamera(guarded, registration: registration, supportsGeotag: canTag)
    }

    func wakeWifi() async throws -> CameraWifiCredentials {
        try await exclusively { try await FujiWifiWake.run(gatt) }
    }

    func backup(progress: @escaping @Sendable (Int) -> Void) async throws -> FujiBLEFlows.SettingsBackup {
        try await exclusively { try await FujiBLEFlows.backupSettings(gatt, progress: progress) }
    }

    private func exclusively<T>(_ body: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard !busy else { throw FujiBLEError.busy }
        busy = true
        defer { busy = false }
        guard await gatt.isLinkUp else { throw FujiBLEError.disconnected("before request") }
        let result = try await body()
        try Task.checkCancellation()
        return result
    }
}
