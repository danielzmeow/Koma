import Foundation
import FujiKit

typealias WifiKeepAliveProbe = @Sendable (FujiWifiCamera) async -> Bool

enum WifiKeepAlive {
    nonisolated static let probe: WifiKeepAliveProbe = { await $0.keepAlive(idle: .zero) }
}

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
    private let keepAliveInterval: Duration
    private let keepAliveProbe: WifiKeepAliveProbe
    private var joinedSSID: String?
    private(set) var camera: FujiWifiCamera?
    private var keepAlive: Task<Void, Never>?

    init(
        network: Network,
        keepAliveInterval: Duration = .seconds(4),
        keepAliveProbe: @escaping WifiKeepAliveProbe = WifiKeepAlive.probe
    ) {
        self.network = network
        self.keepAliveInterval = keepAliveInterval
        self.keepAliveProbe = keepAliveProbe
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

    /// Polls the camera when this session is quiet. A false result only counts as a miss when no
    /// local work is in flight, because FujiKit also returns false when the wire is busy. Two
    /// consecutive quiet misses mean the camera left Wi-Fi; onRemoteExit is called on the actor
    /// and this task returns immediately so close() never waits on the task that reported the exit.
    func startKeepAlive(
        isBusy: @escaping @MainActor () -> Bool = { false },
        onRemoteExit: @escaping @MainActor () -> Void = {}
    ) {
        guard let camera, keepAlive == nil else { return }
        let interval = keepAliveInterval
        let probe = keepAliveProbe
        let missesBeforeExit = 2
        keepAlive = Task { @MainActor [weak self] in
            var consecutiveMisses = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval) } catch { return }
                guard !Task.isCancelled, let self, self.camera === camera else { return }
                if isBusy() {
                    consecutiveMisses = 0
                    continue
                }
                let alive = await probe(camera)
                guard !Task.isCancelled, self.camera === camera else { return }
                if isBusy() {
                    consecutiveMisses = 0
                    continue
                }
                if alive {
                    consecutiveMisses = 0
                } else {
                    consecutiveMisses += 1
                    if consecutiveMisses >= missesBeforeExit {
                        onRemoteExit()
                        return
                    }
                }
            }
        }
    }

    func close() async {
        let keepAlive = keepAlive
        self.keepAlive = nil
        keepAlive?.cancel()
        await keepAlive?.value
        await camera?.close()
        camera = nil
        if let joinedSSID {
            network.leave(joinedSSID)
            self.joinedSSID = nil
        }
    }
}
