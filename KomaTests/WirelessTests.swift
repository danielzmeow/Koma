import CoreLocation
import Foundation
import FujiKit
import Synchronization
import Testing
@testable import Koma

@MainActor
@Suite(.serialized)
struct WirelessTests {
    @Test func pairingAdvertisements() throws {
        func candidate(_ kind: FujiAdvert.Kind, _ token: Data? = nil) -> DiscoveredCamera? {
            CameraScanner.pairingCandidate(FujiAdvert(kind: kind, tag: "1D7B8", token: token),
                                           id: UUID(), name: "X-E5", rssi: -50)
        }
        let key = Data([1, 2, 3, 4])
        #expect(candidate(.other) == nil)
        #expect(candidate(.basic) == nil)
        #expect(candidate(.basicStandby, key) == nil)
        #expect(candidate(.basicPairing, Data([1])) == nil)
        #expect(candidate(.basicPairing, key)?.token == key)
        #expect(candidate(.securePairing)?.serial == Data("1D7B8".utf8))
        #expect(candidate(.reconnect)?.fujifilmVariant == .secure)
    }

    @Test func basicRegistrationAndOpenAP() async throws {
        let fake = FakeFujiBLECamera()
        try await fake.connect(pairing: true, timeout: .seconds(1))
        let before = fake.record.writes.count
        await #expect(throws: FujiBLEError.pairingKeyMissing) {
            try await RegisteredCamera.register(fake, name: "Koma", token: nil)
        }
        #expect(fake.record.writes.count == before)
        let camera = try await RegisteredCamera.register(fake, name: "Koma", token: fake.standbyToken)
        #expect(camera.variant == .basic)
        #expect(fake.record.writes[before].value == fake.standbyToken)
        #expect(fake.record.writes.last?.value == Data("Koma\0".utf8))
        let credentials = try await camera.wakeWifi()
        #expect(!credentials.hidden && credentials.password.isEmpty)
        #expect(fake.record.wifiLaunches == 1)
        fake.disconnect()
        await #expect(throws: FujiBLEError.self) { try await camera.wakeWifi() }
        #expect(fake.record.wifiLaunches == 1)
    }

    @Test func secureRegistrationWakeAndBackup() async throws {
        let fake = FakeFujiBLECamera(scenario: .secureFirmware)
        try await fake.connect(pairing: true, timeout: .seconds(1))
        fake.secureStatus = 0x00009607
        let before = fake.record.writes.count
        let camera = try await RegisteredCamera.register(fake, name: String(repeating: "相机", count: 10), token: nil)
        #expect(camera.variant == .secure && camera.supportsGeotag)
        #expect(fake.record.writes[before].value == Data([7, 0x96, 0, 0x20]))
        #expect(camera.clientName.utf8.count < 30)
        #expect(fake.record.writes.last?.value == Data(camera.clientName.utf8) + Data([0]))
        let credentials = try await camera.wakeWifi()
        #expect(credentials.hidden && !credentials.password.isEmpty)
        #expect(fake.record.writes.last?.value == Data([3, 0]))
        let backup = try await camera.backup { _ in }
        #expect(backup.data == fake.settings)
        #expect(backup.checksumOK == true)
        #expect(fake.record.connections == 1 && fake.record.restoreRequests == 0)
    }

    @Test func geotagWireFormatAndFreshness() throws {
        let time = Date(timeIntervalSince1970: 0)
        let fix = CLLocation(coordinate: .init(latitude: 1, longitude: -1), altitude: -3,
                             horizontalAccuracy: 1, verticalAccuracy: 1, course: 0, speed: 1.25, timestamp: time)
        let bytes = try #require(FujifilmDriver.packet(for: fix, writesSpeed: true, now: time.addingTimeInterval(29.9)))
        #expect(bytes == Data([0x80, 0x96, 0x98, 0, 0x80, 0x69, 0x67, 0xff, 0xfd, 0xff, 0xff, 0xff,
                               125, 0, 0, 0, 0xb2, 7, 1, 1, 0, 0, 0]))
        let off = try #require(FujifilmDriver.packet(for: fix, writesSpeed: false, now: time))
        #expect(off[12..<16] == Data(count: 4))
        #expect(FujifilmDriver.packet(for: fix, writesSpeed: true, now: time.addingTimeInterval(30)) == nil)
    }

    @Test func lateResponseCannotSatisfyNextRead() async throws {
        let requests = GATTRequests()
        let key = GATTRequests.Key.read("test")
        var sent = false
        let task = Task { try await requests.perform(key, timeout: .seconds(2)) { sent = true } }
        try await wait { sent }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        await #expect(throws: FujiBLEError.busy) { try await requests.perform(key, timeout: .seconds(1)) }
        #expect(requests.finish(key, .success(Data([0]))))
        let value = try await requests.perform(key, timeout: .seconds(1)) {
            requests.finish(key, .success(Data([1])))
        }
        #expect(value == Data([1]))
        #expect(!requests.finish(key, .success(Data())))
    }

    @Test func deadlinesAndDisconnect() async throws {
        let requests = GATTRequests()
        var timedOut = false
        requests.onTimeout = { _ in timedOut = true }
        await #expect(throws: FujiBLEError.self) { try await requests.perform(.value("ap"), timeout: .zero) }
        #expect(!timedOut)
        await #expect(throws: FujiBLEError.self) { try await requests.perform(.write("fix"), timeout: .zero) }
        #expect(timedOut)
        await #expect(throws: FujiBLEError.disconnected("paused")) {
            try await requests.perform(.subscribe("x"), timeout: .seconds(1)) { requests.invalidate("paused") }
        }
        await #expect(throws: FujiBLEError.self) { try await requests.perform(.read("x"), timeout: .zero) }
    }

    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw ImportError.timeout("test condition") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func manualGalleryUsesExistingNetwork() async throws {
        let fake = FakeFujiWifiCamera(frames: FakeFujiWifiCamera.sampleCard(jpegBytes: 4096))
        let port = try await fake.start()
        defer { fake.stop() }
        let service = PhotoTransferService(network: .init(
            transport: .init(host: "127.0.0.1", port: port),
            join: { _ in Issue.record("Unexpected join") }, leave: { _ in Issue.record("Unexpected leave") }
        ))
        service.connectWifi(.manual(nil, clientName: "Koma"))
        try await wait { !service.wifiPhase.isBusy }
        #expect(service.wifiPhase.isConnected)
        #expect(service.remoteItems.count == 5)
        #expect(service.remoteItems.allSatisfy { $0.kind == .jpeg })
        let item = try #require(service.remoteItems.first)
        service.loadThumbnailIfNeeded(for: item)
        try await wait { service.thumbnails[item.id] != nil }
        service.disconnectCamera()
        try await wait { fake.record.goodbyes == 1 }
        #expect(service.remoteItems.isEmpty && service.wifiPhase == .idle)
    }

    @Test(arguments: [false, true])
    func importWaitsForInFlightWifiThumbnail(selected: Bool) async throws {
        var behavior = FakeFujiWifiCamera.Behavior()
        behavior.silentOperations = [PTP.Op.getThumb]
        let frames = FakeFujiWifiCamera.sampleCard(todayCount: 1, olderCount: 0, jpegBytes: 4096)
        let fake = FakeFujiWifiCamera(frames: frames, behavior: behavior)
        let port = try await fake.start()
        defer { fake.stop() }
        let log = NetworkLog()
        let service = PhotoTransferService(network: log.network(port))
        defer { service.disconnectCamera() }
        service.connectWifi(.manual(.init(ssid: "test"), clientName: "Koma"))
        try await wait { !service.wifiPhase.isBusy }
        let item = try #require(service.remoteItems.first)
        service.loadThumbnailIfNeeded(for: item)
        try await wait { fake.record.commands.last?.op == PTP.Op.getThumb }
        let commands = fake.record.commands

        if selected {
            service.toggleSelection(item)
            service.downloadSelected()
        } else {
            service.importNew(todayOnly: false)
        }

        // The camera leaves GetThumb pending. Give an accidental cancellation
        // time to trigger a reconnect, well before the transport's read timeout.
        try await Task.sleep(for: .seconds(1))
        #expect(service.isImporting)
        #expect(fake.record.commands == commands)
        #expect(log.events == ["join"])

        service.disconnectCamera()
        try await wait { !service.isImporting && log.events == ["join", "leave"] }
    }
}

extension WirelessTests {
    @Test func cancellationThenImmediateRetryOnSameSSID() async throws {
        let ble = FakeFujiBLECamera(scenario: .secureFirmware)
        try await ble.connect(pairing: true, timeout: .seconds(1))
        let registered = try await RegisteredCamera.register(ble, name: "Koma", token: nil)
        var behavior = FakeFujiWifiCamera.Behavior()
        behavior.silentFirstInit = true
        let fake = FakeFujiWifiCamera(frames: [], behavior: behavior)
        let port = try await fake.start()
        defer { fake.stop() }
        let log = NetworkLog()
        let service = PhotoTransferService(network: log.network(port))
        service.connectWifi(.bluetooth(registered))
        try await wait { !fake.record.initPackets.isEmpty }
        #expect(service.wifiCredentials?.hidden == true)
        service.disconnectCamera()
        #expect(service.wifiCredentials == nil && service.cameraPrompt == nil)
        service.connectWifi(.bluetooth(registered))
        try await wait { !service.wifiPhase.isBusy }
        #expect(service.wifiPhase.isConnected)
        #expect(log.events == ["join", "leave", "join"])
        #expect(ble.record.connections == 1 && ble.record.wifiLaunches == 2)
        let packet = try #require(fake.record.initPackets.last)
        #expect(packet.dropFirst(28) == FujiPTPIP.initPacket(clientName: registered.clientName).dropFirst(28))
        service.disconnectCamera()
        try await wait { log.events.count == 4 }
        #expect(log.events.last == "leave")
    }

    @Test func failedPTPReleasesHotspot() async throws {
        var behavior = FakeFujiWifiCamera.Behavior()
        behavior.wrongInitGUID = true
        let fake = FakeFujiWifiCamera(frames: [], behavior: behavior)
        let port = try await fake.start()
        defer { fake.stop() }
        let log = NetworkLog()
        let service = PhotoTransferService(network: log.network(port))
        service.connectWifi(.manual(CameraWifiCredentials(ssid: "test"), clientName: "Koma"))
        try await wait { log.events == ["join", "leave"] }
        guard case .failed = service.wifiPhase else {
            Issue.record("Expected gallery failure")
            return
        }
        #expect(service.remoteItems.isEmpty && service.wifiCredentials == nil)
        #expect(fake.record.commands.isEmpty)
    }

    @Test func wakeAndBackupCannotOverlap() async throws {
        let fake = FakeFujiBLECamera(scenario: .busy)
        try await fake.connect(pairing: true, timeout: .seconds(1))
        let camera = try await RegisteredCamera.register(fake, name: "Koma", token: fake.standbyToken)
        let wake = Task { try await camera.wakeWifi() }
        try await wait { fake.record.wifiLaunches == 1 }
        await #expect(throws: FujiBLEError.busy) { try await camera.backup { _ in } }
        #expect(fake.record.backupRequests == 0)
        wake.cancel()
        await #expect(throws: CancellationError.self) { try await wake.value }
        fake.scenario = .ok
        _ = try await camera.wakeWifi()
        #expect(fake.record.wifiLaunches == 2)
    }
}


private final class NetworkLog: Sendable {
    private let history = Mutex<[String]>([])
    var events: [String] { history.withLock { $0 } }

    func network(_ port: UInt16) -> CameraWifiSession.Network {
        .init(transport: .init(host: "127.0.0.1", port: port, initAttempts: 1),
              join: { _ in self.history.withLock { $0.append("join") } },
              leave: { _ in self.history.withLock { $0.append("leave") } })
    }
}

extension WirelessTests {
    @Test func reconnectPolicy() {
        func recovery(_ state: CameraConnectionState, attempt: Int = 1, pairing: Bool = false,
                      error: Error = FujiBLEError.disconnected("test")) -> GeotagCameraService.Recovery {
            GeotagCameraService.recovery(after: error, state: state, dropped: true, pairing: pairing, attempts: attempt)
        }
        #expect(recovery(.ready) == .reconnect)
        #expect(recovery(.ready, error: FujiBLEError.staleBond("X-E5")) == .stop)
        #expect(recovery(.handshaking, pairing: true) == .retry)
        #expect(recovery(.handshaking, attempt: 3, pairing: true) == .stop)
        #expect(recovery(.connecting, attempt: 3, pairing: true) == .stop)
        #expect(GeotagCameraService.recovery(after: FujiBLEError.pairingKeyMissing, state: .handshaking,
                                             dropped: false, pairing: false, attempts: 1) == .stop)
    }

    @Test func rejectedLocationSubscriptionDoesNotStartGPS() async throws {
        let link = DelayedWrites()
        let camera = try await RegisteredCamera.register(link, name: "Koma", token: Data([1, 2, 3, 4]))
        #expect(camera.variant == .basic)
        #expect(!camera.supportsGeotag)
        #expect(link.writes == 0)
    }

    @Test func cancelDuringLateHotspotAcceptance() async throws {
        let gate = JoinGate()
        let service = PhotoTransferService(network: .init(
            transport: .init(host: "127.0.0.1", port: 1, initAttempts: 1),
            join: { _ in await gate.join() },
            leave: { ssid in gate.left.withLock { $0.append(ssid) } }
        ))
        service.connectWifi(.manual(.init(ssid: "test"), clientName: "Koma"))
        try await wait { gate.reply != nil }
        service.cancelActiveOperation()
        gate.reply?.resume()
        try await wait { gate.left.withLock { $0 } == ["test"] }
        #expect(service.wifiPhase == .idle)
        #expect(service.lastError == nil && service.wifiCredentials == nil)
    }

    @Test func geotagAcknowledgementsAndCoalescing() async throws {
        let host = GPSHost()
        let link = DelayedWrites()
        let driver = FujifilmDriver(host: host, link: link)
        host.currentLocation = host.fix(1)
        driver.pushGeotag()
        try await wait { link.writes == 1 }
        host.currentLocation = host.fix(2)
        driver.pushGeotag()
        host.currentLocation = host.fix(3)
        driver.pushGeotag()
        #expect(host.latitudes.isEmpty)
        link.reply(.success(Data()))
        try await wait { link.writes == 2 }
        #expect(host.latitudes == [1])
        link.reply(.success(Data()))
        try await wait { host.latitudes.count == 2 }
        #expect(host.latitudes == [1, 3])
        driver.pushGeotag()
        try await wait { link.writes == 3 }
        link.reply(.failure(FujiBLEError.busy))
        try await wait { host.failures == 1 }
        #expect(host.latitudes == [1, 3])
        driver.pushGeotag()
        try await wait { link.writes == 4 }
        driver.stop()
        link.reply(.success(Data()))
        await Task.yield()
        #expect(host.latitudes == [1, 3])
    }

    @Test func downloadResumesAfterDroppedSocket() async throws {
        var behavior = FakeFujiWifiCamera.Behavior()
        behavior.dropAfterPartialBytes = 1_100_000
        let frames = FakeFujiWifiCamera.sampleCard(todayCount: 1, olderCount: 0, jpegBytes: 2_500_000)
        let fake = FakeFujiWifiCamera(frames: frames, behavior: behavior)
        let port = try await fake.start()
        defer { fake.stop() }
        let log = NetworkLog()
        let wifi = CameraWifiSession(network: log.network(port))
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".JPG")
        defer { try? FileManager.default.removeItem(at: destination) }
        _ = try await wifi.open(credentials: .init(ssid: "test"), clientName: "Koma", photoSize: .original,
                                onConnecting: {}, prompt: { _ in })
        let camera = try #require(wifi.camera)
        let items = try await camera.list(hint: ListHint(since: nil, last: nil))
        let item = try #require(items.first)
        _ = try await camera.download(item, to: destination) { _, _ in }
        let downloaded = try Data(contentsOf: destination)
        #expect(downloaded == frames[0].data)
        #expect(fake.record.drops == 1)
        #expect(await camera.refusedOperations.isEmpty)
        await wifi.close()
        #expect(log.events == ["join", "join", "leave"])
    }

    @Test func backgroundLocationPolicyRespectsAuthorizationAndAppState() {
        let disarmed = LocationService.BackgroundPolicy.resolve(
            authorization: .authorizedAlways, isArmed: false, isUpdating: false, inBackground: false
        )
        #expect(!disarmed.allowsBackgroundUpdates)
        #expect(!disarmed.keepBackgroundActivitySession)
        #expect(!disarmed.createBackgroundActivitySession)

        let alwaysSleepingBG = LocationService.BackgroundPolicy.resolve(
            authorization: .authorizedAlways, isArmed: true, isUpdating: false, inBackground: true
        )
        #expect(!alwaysSleepingBG.allowsBackgroundUpdates)
        #expect(!alwaysSleepingBG.showsBackgroundIndicator)
        #expect(!alwaysSleepingBG.keepBackgroundActivitySession)
        #expect(!alwaysSleepingBG.createBackgroundActivitySession)

        let alwaysAcquiringBG = LocationService.BackgroundPolicy.resolve(
            authorization: .authorizedAlways, isArmed: true, isUpdating: true, inBackground: true
        )
        #expect(alwaysAcquiringBG.allowsBackgroundUpdates)
        #expect(!alwaysAcquiringBG.showsBackgroundIndicator)
        #expect(!alwaysAcquiringBG.keepBackgroundActivitySession)
        #expect(!alwaysAcquiringBG.createBackgroundActivitySession)

        let whenInUseFG = LocationService.BackgroundPolicy.resolve(
            authorization: .authorizedWhenInUse, isArmed: true, isUpdating: true, inBackground: false
        )
        #expect(whenInUseFG.allowsBackgroundUpdates)
        #expect(whenInUseFG.keepBackgroundActivitySession)
        #expect(whenInUseFG.createBackgroundActivitySession)

        // WhenInUse must retain its foreground-created session while armed in background
        // even when GPS is sleeping between requests, so subsequent wakes can receive fixes.
        let whenInUseSleepingBG = LocationService.BackgroundPolicy.resolve(
            authorization: .authorizedWhenInUse, isArmed: true, isUpdating: false, inBackground: true
        )
        #expect(!whenInUseSleepingBG.allowsBackgroundUpdates)
        #expect(whenInUseSleepingBG.keepBackgroundActivitySession)
        #expect(!whenInUseSleepingBG.createBackgroundActivitySession)

        let whenInUseDisarmed = LocationService.BackgroundPolicy.resolve(
            authorization: .authorizedWhenInUse, isArmed: false, isUpdating: false, inBackground: true
        )
        #expect(!whenInUseDisarmed.allowsBackgroundUpdates)
        #expect(!whenInUseDisarmed.keepBackgroundActivitySession)
        #expect(!whenInUseDisarmed.createBackgroundActivitySession)

        let denied = LocationService.BackgroundPolicy.resolve(
            authorization: .denied, isArmed: true, isUpdating: true, inBackground: false
        )
        #expect(!denied.allowsBackgroundUpdates)
        #expect(!denied.keepBackgroundActivitySession)
    }

    @Test func backgroundGPSAcquiresOneShotReusesFreshCacheAndSleepsImmediately() async throws {
        var currentTime = Date(timeIntervalSince1970: 1_700_000_000)
        let firstFixTime = currentTime
        var delivered: [CLLocation] = []
        var logs: [String] = []

        let environment = AcquisitionEnvironment()
        let service = LocationService(
            isInBackground: { environment.systemReportsBackground },
            now: { currentTime },
            sleep: { try await environment.sleep($0) },
            initialAuthorization: .authorizedAlways
        )
        defer {
            service.stop()
            environment.finishAll()
        }
        service.onLocation = { delivered.append($0) }
        service.onLog = { logs.append($0) }

        func makeFix(lat: Double, accuracy: Double = 8, age: TimeInterval = 0) -> CLLocation {
            CLLocation(
                coordinate: .init(latitude: lat, longitude: 121.45),
                altitude: 12,
                horizontalAccuracy: accuracy,
                verticalAccuracy: 5,
                timestamp: currentTime.addingTimeInterval(-age)
            )
        }

        // Disarmed requests are ignored.
        #expect(!service.requestFixForCamera())
        #expect(!service.isArmed && !service.isUpdating)

        // Foreground start streams continuously.
        service.start()
        #expect(service.isArmed && service.isUpdating && !service.isAwaitingBackgroundFix)
        service.handleLocationUpdate(makeFix(lat: 31.20))
        #expect(delivered.count == 1)

        // Entering background with a fresh fix immediately puts GPS to sleep (0s wait).
        environment.systemReportsBackground = true
        service.handleDidEnterBackground()
        #expect(service.isArmed && !service.isUpdating && !service.isAwaitingBackgroundFix)
        #expect(logs.last == "GPS paused (background idle).")

        currentTime = currentTime.addingTimeInterval(10)
        #expect(service.requestFixForCamera())
        #expect(!service.isUpdating)
        currentTime = currentTime.addingTimeInterval(10)
        #expect(service.requestFixForCamera())
        #expect(!service.isUpdating)
        #expect(service.location?.timestamp == firstFixTime)
        #expect(service.cameraLocation?.timestamp == firstFixTime)

        currentTime = firstFixTime.addingTimeInterval(25)
        #expect(!service.requestFixForCamera())
        #expect(service.cameraLocation == nil)
        #expect(service.isUpdating && service.isAwaitingBackgroundFix)
        #expect(logs.last == "GPS resumed (camera request).")
        try await wait { environment.pending == [.seconds(5)] }

        service.handleLocationUpdate(makeFix(lat: 31.20, age: 25))
        #expect(service.isUpdating && delivered.count == 1)

        currentTime = currentTime.addingTimeInterval(1)
        let accurateFix = makeFix(lat: 31.21, accuracy: 65, age: 0.5)
        service.handleLocationUpdate(accurateFix)
        #expect(delivered.count == 2)
        #expect(delivered.last?.coordinate.latitude == 31.21)
        #expect(service.location?.timestamp == accurateFix.timestamp)
        #expect(service.isArmed && !service.isUpdating && !service.isAwaitingBackgroundFix)
        #expect(logs.last == "GPS paused (fix delivered).")
        environment.finishAll()

        currentTime = currentTime.addingTimeInterval(30)
        #expect(!service.requestFixForCamera())
        #expect(service.isUpdating)
        service.handleLocationUpdate(makeFix(lat: 31.22, accuracy: 150, age: 0))
        #expect(service.isUpdating && delivered.count == 2)
        try await wait { environment.pending.count == 2 }
        #expect(environment.pending.contains(.seconds(5)))
        #expect(environment.pending.contains(.seconds(2)))
        currentTime = currentTime.addingTimeInterval(2)
        try environment.finish(.seconds(2))
        try await wait { !service.isUpdating }
        #expect(delivered.count == 3)
        #expect(delivered.last?.coordinate.latitude == 31.22)
        #expect(logs.last == "GPS paused (fix delivered).")
        environment.finishAll()

        currentTime = currentTime.addingTimeInterval(30)
        #expect(!service.requestFixForCamera())
        #expect(service.isUpdating)
        service.handleLocationUpdate(makeFix(lat: 31.23, accuracy: 150.01))
        try await wait { !environment.pending.isEmpty }
        #expect(environment.pending == [.seconds(5)])
        currentTime = currentTime.addingTimeInterval(5)
        try environment.finish(.seconds(5))
        try await wait { !service.isUpdating }
        #expect(service.isArmed && !service.isUpdating && !service.isAwaitingBackgroundFix)
        #expect(delivered.count == 3)
        #expect(logs.last == "GPS paused (no fix).")
        #expect(service.backgroundCameraRequests == 5)
        #expect(service.backgroundCacheHits == 2)
        #expect(service.backgroundAcquisitionCount == 3)
        #expect(service.backgroundAcquisitionActiveDuration == 8)

        // Returning to foreground while UIKit still reports `.background` must wake GPS
        // and stay in foreground mode (no background sleep).
        service.handleWillEnterForeground()
        #expect(service.isUpdating && !service.isAwaitingBackgroundFix)
        environment.systemReportsBackground = false
        service.handleDidBecomeActive()
        #expect(service.isUpdating && !service.isAwaitingBackgroundFix)

        // Stopping disarms completely.
        service.stop()
        #expect(logs.last?.hasPrefix("Background GPS • 3 acquisitions") == true)
        #expect(logs.last?.contains("cache 2/5") == true)
        #expect(!service.isArmed && !service.isUpdating)
        #expect(!service.requestFixForCamera())
        #expect(!service.isUpdating)
    }

    @Test func backgroundGPSCooldownSurvivesReconnectsAndResetsAfterGoodFix() async throws {
        var currentTime = Date(timeIntervalSince1970: 1_700_000_000)
        let environment = AcquisitionEnvironment()
        let service = LocationService(
            isInBackground: { true },
            now: { currentTime },
            sleep: { try await environment.sleep($0) },
            initialAuthorization: .authorizedAlways
        )
        defer {
            service.stop()
            environment.finishAll()
        }

        func fix(accuracy: CLLocationAccuracy) -> CLLocation {
            CLLocation(coordinate: .init(latitude: 31.2, longitude: 121.45), altitude: 12,
                       horizontalAccuracy: accuracy, verticalAccuracy: 5, timestamp: currentTime)
        }

        service.start()
        for (index, cooldown) in [10.0, 20, 40, 60, 60].enumerated() {
            #expect(service.isAwaitingBackgroundFix)
            #expect(!service.requestFixForCamera())
            #expect(!service.requestFixForCamera())
            #expect(service.backgroundAcquisitionCount == index + 1)
            let timeout: Duration = index == 0 ? .seconds(10) : .seconds(5)
            if index == 1 {
                service.handleLocationUpdate(fix(accuracy: 66))
                try await wait { environment.pending.count == 2 }
                currentTime = currentTime.addingTimeInterval(2)
                try environment.finish(.seconds(2))
            } else {
                try await wait { !environment.pending.isEmpty }
                #expect(environment.pending == [timeout])
                currentTime = currentTime.addingTimeInterval(index == 0 ? 10 : 5)
                try environment.finish(timeout)
            }
            try await wait { !service.isUpdating }
            environment.finishAll()

            for delay in [0.0, cooldown - 1] {
                let failedAt = currentTime
                currentTime = failedAt.addingTimeInterval(delay)
                service.stop()
                service.start()
                #expect(!service.requestFixForCamera())
                #expect(service.isArmed && !service.isUpdating && !service.isAwaitingBackgroundFix)
                #expect(service.backgroundAcquisitionCount == index + 1)
                currentTime = failedAt
            }
            currentTime = currentTime.addingTimeInterval(cooldown)
            #expect(!service.isUpdating)
            #expect(!service.requestFixForCamera())
        }

        try await wait { environment.pending == [.seconds(5)] }
        service.handleLocationUpdate(fix(accuracy: 65))
        #expect(!service.isUpdating)
        #expect(service.requestFixForCamera())
        environment.finishAll()

        currentTime = currentTime.addingTimeInterval(25)
        #expect(!service.requestFixForCamera())
        try await wait { environment.pending == [.seconds(5)] }
        currentTime = currentTime.addingTimeInterval(5)
        try environment.finish(.seconds(5))
        try await wait { !service.isUpdating }
        #expect(!service.requestFixForCamera())
        #expect(!service.isUpdating)

        currentTime = currentTime.addingTimeInterval(10)
        #expect(!service.requestFixForCamera())
        #expect(service.isAwaitingBackgroundFix)
        try await wait { environment.pending == [.seconds(5)] }

        service.stop()
        environment.finishAll()
        service.start()
        #expect(!service.requestFixForCamera())
        #expect(!service.isUpdating)

        service.handleWillEnterForeground()
        #expect(service.isUpdating && !service.isAwaitingBackgroundFix)
        service.handleLocationUpdate(fix(accuracy: 150.01))
        #expect(service.cameraLocation != nil)
        service.handleDidEnterBackground()
        #expect(service.cameraLocation == nil)
        #expect(!service.requestFixForCamera())
        #expect(!service.isUpdating && !service.isAwaitingBackgroundFix)

        service.handleWillEnterForeground()
        #expect(service.isUpdating && !service.isAwaitingBackgroundFix)
        service.handleLocationUpdate(fix(accuracy: 65))
        service.handleDidEnterBackground()
        #expect(service.requestFixForCamera())
        #expect(!service.isUpdating)

        currentTime = currentTime.addingTimeInterval(25)
        #expect(!service.requestFixForCamera())
        try await wait { environment.pending == [.seconds(5)] }
        currentTime = currentTime.addingTimeInterval(5)
        try environment.finish(.seconds(5))
        try await wait { !service.isUpdating }
        currentTime = currentTime.addingTimeInterval(10)
        #expect(!service.requestFixForCamera())
        #expect(service.isAwaitingBackgroundFix)
    }

    @Test func locationStartsWhenAuthorizationGrantedAfterCameraConnects() {
        let service = LocationService(
            isInBackground: { false },
            initialAuthorization: .notDetermined
        )
        service.start()
        #expect(service.isArmed && !service.isUpdating)

        service.handleAuthorizationChange(.authorizedAlways)
        #expect(service.isArmed && service.isUpdating)

        service.handleAuthorizationChange(.denied)
        #expect(service.isArmed && !service.isUpdating && service.location == nil)
    }
}

@MainActor
private final class AcquisitionEnvironment {
    var systemReportsBackground = false
    private var waiters: [(Duration, CheckedContinuation<Void, Never>)] = []
    var pending: [Duration] { waiters.map { $0.0 } }

    func sleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        await withCheckedContinuation { waiters.append((duration, $0)) }
        try Task.checkCancellation()
    }

    func finish(_ duration: Duration) throws {
        let index = try #require(waiters.firstIndex { $0.0 == duration })
        waiters.remove(at: index).1.resume()
    }

    func finishAll() {
        let remaining = waiters
        waiters.removeAll()
        for (_, continuation) in remaining {
            continuation.resume()
        }
    }
}

@MainActor
private final class GPSHost: DriverHost {
    var currentLocation: CLLocation?
    let writesSpeed = false
    var latitudes: [Double] = []
    var failures = 0

    func fix(_ latitude: Double) -> CLLocation {
        CLLocation(coordinate: .init(latitude: latitude, longitude: 0), altitude: 0,
                   horizontalAccuracy: 1, verticalAccuracy: 1, timestamp: .now)
    }
    func driverDidSendGeotag(_ coordinate: CLLocationCoordinate2D) { latitudes.append(coordinate.latitude) }
    func driverLog(_ message: String) { failures += 1 }
}

@MainActor
private final class DelayedWrites: GATTClient {
    let pending = GATTRequests()
    var writes = 0
    var isLinkUp: Bool { true }

    func write(_ characteristic: String, _ value: Data) async throws {
        if characteristic == FujiBLE.pairingToken || characteristic == FujiBLE.clientName { return }
        #expect(characteristic == FujiBLE.locationFix)
        _ = try await pending.perform(.write(characteristic), timeout: .seconds(1)) { writes += 1 }
    }
    func reply(_ result: Result<Data, Error>) { pending.finish(.write(FujiBLE.locationFix), result) }
    func has(_ characteristic: String) async -> Bool {
        [FujiBLE.pairingToken, FujiBLE.locationFix, FujiBLE.locationRequest].contains(characteristic)
    }
    func read(_ characteristic: String) async throws -> Data { throw FujiBLEError.notPaired }
    func subscribe(_ characteristic: String) async -> Bool { false }
    func nextValue(_ characteristic: String, timeout: Duration) async -> Data? { nil }
    func drain(_ characteristic: String) async -> [Data] { [] }
}


@MainActor
private final class JoinGate {
    var reply: CheckedContinuation<Void, Never>?
    nonisolated let left = Mutex<[String]>([])

    func join() async {
        await withCheckedContinuation { reply = $0 }
    }
}
