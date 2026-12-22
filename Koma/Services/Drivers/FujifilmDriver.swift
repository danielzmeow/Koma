import CoreLocation
import Foundation
import FujiKit

/// Koko geotag delivery policy on the same GATT link as FujiKit registration.
/// Coalesce fresh fixes during a write and count only acknowledged packets.
@MainActor
final class FujifilmDriver {
    private weak var host: DriverHost?
    private let link: any GATTClient
    private var pending: Task<Void, Never>?
    private var needsLatestFix = false

    init(host: DriverHost, link: any GATTClient) {
        self.host = host
        self.link = link
    }

    func configureInterval(for variant: CameraVariant) async {
        guard variant == .secure, await link.has(FujiBLE.geotagInterval) else { return }
        do {
            try await link.write(FujiBLE.geotagInterval, FujifilmProtocol.geotagInterval)
        } catch {
            host?.driverLog("Using camera's default geotag interval: \(error)")
        }
    }

    func stop() {
        pending?.cancel()
        host = nil
    }

    func pushGeotag() {
        guard pending == nil else {
            needsLatestFix = true
            return
        }
        guard let host, let location = host.currentLocation,
              let packet = Self.packet(for: location, writesSpeed: host.writesSpeed) else { return }

        pending = Task { [weak self, link] in
            do {
                try await link.write(FujiBLE.locationFix, packet)
                self?.host?.driverDidSendGeotag(location.coordinate)
            } catch {
                self?.host?.driverLog("Geotag write failed: \(error)")
            }
            guard let self else { return }
            self.pending = nil
            if self.needsLatestFix {
                self.needsLatestFix = false
                self.pushGeotag()
            }
        }
    }

    static func packet(for fix: CLLocation, writesSpeed: Bool, now: Date = .now) -> Data? {
        guard fix.horizontalAccuracy >= 0, abs(fix.timestamp.timeIntervalSince(now)) < 30,
              CLLocationCoordinate2DIsValid(fix.coordinate),
              Int32(exactly: fix.altitude.rounded()) != nil else { return nil }
        let speed = writesSpeed && fix.speed > 0 ? fix.speed : 0
        guard Int32(exactly: (speed * 100).rounded()) != nil else { return nil }
        return FujiBLE.encodeLocation(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude,
                                      altitude: fix.altitude, speed: speed, time: fix.timestamp)
    }
}
