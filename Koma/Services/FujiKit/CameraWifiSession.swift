import Foundation
import FujiKit

/// Lifetime of one gallery, including its optional joinOnce configuration.
/// FujiKit owns AP negotiation, DHCP checks, read-only PTP/IP and wire retries.
@MainActor
final class CameraWifiSession {
    enum Access {
        case bluetooth(RegisteredCamera)
        case manual(CameraWifiCredentials?, clientName: String)
    }

    nonisolated struct Network: Sendable {
        var transport = FujiPTPIPTransport.Config()
        var join: @Sendable (CameraWifiCredentials) async throws -> Void = { try await HotspotWifiJoiner.join($0) }
        var leave: @Sendable (String) -> Void = { HotspotWifiJoiner.leave($0) }
    }

    let id = UUID()
    private let network: Network
    private var joinedSSID: String?
    private(set) var camera: FujiWifiCamera?
    private var keepAlive: Task<Void, Never>?

    init(network: Network) {
        self.network = network
    }

    func open(
        credentials: CameraWifiCredentials?, clientName: String, photoSize: PhotoSize,
        onConnecting: () -> Void, prompt: @escaping @MainActor @Sendable (String) -> Void
    ) async throws -> FujiWifiCamera.Gallery {
        try Task.checkCancellation()
        if let credentials {
            try await network.join(credentials)
            joinedSSID = credentials.ssid
        }
        try Task.checkCancellation()
        onConnecting()
        var config = FujiWifiCamera.Config(transport: network.transport)
        config.transport.clientName = clientName
        config.photoSize = photoSize
        let camera = FujiWifiCamera(config: config, prompt: { text in
            Task { @MainActor in prompt(text) }
        }, rejoin: credentials.map { creds in
            { @Sendable [network] in
                do {
                    try Task.checkCancellation()
                    try await network.join(creds)
                    return !Task.isCancelled
                } catch { return false }
            }
        })
        self.camera = camera
        return try await camera.connect()
    }

    func startKeepAlive() {
        guard let camera, keepAlive == nil else { return }
        keepAlive = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                await camera.keepAlive()
            }
        }
    }

    func close() async {
        keepAlive?.cancel()
        await keepAlive?.value
        keepAlive = nil
        await camera?.close()
        camera = nil
        if let joinedSSID {
            network.leave(joinedSSID)
            self.joinedSSID = nil
        }
    }
}
