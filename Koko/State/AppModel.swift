//
//  AppModel.swift
//  Koko
//
//  Top-level orchestrator: wires the camera BLE service, location service and
//  Live Activity together. A single shared instance is created at launch so
//  CoreBluetooth state restoration has somewhere to restore into.
//

import Combine
import CoreLocation
import Foundation

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let camera = GeotagCameraService()
    let location = LocationService()
    private let liveActivity = LiveActivityController()

    /// Rolling in-memory log for the debug view.
    @Published private(set) var logLines: [String] = []

    private var booted = false
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        // Re-publish child changes so views observing AppModel update too.
        camera.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        location.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// Called once from the app delegate at launch.
    func boot() {
        guard !booted else { return }
        booted = true

        camera.locationProvider = { [weak self] in self?.location.location }
        camera.onLog = { [weak self] line in self?.appendLog(line) }

        // Refresh the Live Activity whenever the camera or location changes.
        camera.objectWillChange
            .sink { [weak self] in Task { @MainActor in self?.refreshLiveActivity() } }
            .store(in: &cancellables)
        location.onLocation = { [weak self] _ in
            self?.camera.locationUpdated()
            self?.refreshLiveActivity()
        }

        // Location is expensive, so only run it while a camera is actually
        // connected. Reconnection itself is handled by Bluetooth (a preserved
        // pending connect), so dropping location while the camera sleeps doesn't
        // hurt the walk-stop travel case — it just saves battery.
        camera.$state
            .map { $0 == .handshaking || $0 == .ready }
            .removeDuplicates()
            .sink { [weak self] needsLocation in
                if needsLocation { self?.location.start() } else { self?.location.stop() }
            }
            .store(in: &cancellables)

        camera.bootstrap()

        startLiveActivityIfPaired()
    }

    func requestLocationPermission() {
        location.requestAuthorization()
    }

    /// Master on/off switch surfaced in Settings.
    var isBackgroundActive: Bool { camera.isActive }
    func setBackgroundActive(_ active: Bool) {
        camera.setActive(active)
        if !active { liveActivity.end() }
        else { startLiveActivityIfPaired() }
    }

    // MARK: Pairing surface

    func beginPairing() { camera.startPairingScan() }
    func endPairing() { camera.stopPairingScan() }

    func pair(with discovered: DiscoveredCamera) {
        camera.pair(with: discovered)
        liveActivity.start(cameraName: discovered.displayName)
    }

    func forgetCamera() {
        camera.forget()
        liveActivity.end()
    }

    // MARK: Live Activity

    private func startLiveActivityIfPaired() {
        guard let camera = camera.pairedCamera else { return }
        liveActivity.start(cameraName: camera.displayName)
        refreshLiveActivity()
    }

    private func refreshLiveActivity() {
        guard let paired = camera.pairedCamera else { return }
        liveActivity.update(
            cameraName: paired.displayName,
            isConnected: camera.state == .ready,
            latitude: camera.lastSentCoordinate?.latitude,
            longitude: camera.lastSentCoordinate?.longitude,
            placeName: location.placeName,
            lastSync: camera.lastSyncDate,
            syncCount: camera.syncCount
        )
    }

    private func appendLog(_ line: String) {
        let stamp = Self.timeFormatter.string(from: Date())
        logLines.append("[\(stamp)] \(line)")
        if logLines.count > 200 { logLines.removeFirst(logLines.count - 200) }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()
}
