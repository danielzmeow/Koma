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

    #if DEBUG
    @Published private(set) var debugScenario: DebugScenario = .live
    #endif

    private var booted = false
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        // Wire the Live Activity AppIntent bridge early so background launches
        // triggered from Lock Screen / Dynamic Island buttons always find a handler.
        GeotagIntentBridge.toggleHandler = { [weak self] in
            self?.toggleBackgroundActiveFromIntent()
        }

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

        // Refresh the Live Activity whenever camera state, location fix, or
        // asynchronously reverse-geocoded place name changes.
        camera.objectWillChange
            .sink { [weak self] in Task { @MainActor in self?.refreshLiveActivity() } }
            .store(in: &cancellables)
        location.onLocation = { [weak self] _ in
            self?.camera.locationUpdated()
            self?.refreshLiveActivity()
        }
        location.$placeName
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.refreshLiveActivity() }
            .store(in: &cancellables)

        // Location is expensive, so only run it while a camera is actually
        // connected. Reconnection itself is handled by Bluetooth (a preserved
        // pending connect), so dropping location while the camera sleeps doesn't
        // hurt the walk-stop travel case — it just saves battery.
        camera.$state
            .map { $0 == .handshaking || $0 == .ready }
            .removeDuplicates()
            .sink { [weak self] needsLocation in
                #if DEBUG
                if self?.debugScenario != .live { return }
                #endif
                if needsLocation { self?.location.start() } else { self?.location.stop() }
            }
            .store(in: &cancellables)

        camera.bootstrap()

        syncLiveActivityOnLaunch()
    }

    func requestLocationPermission() {
        location.requestAuthorization()
    }

    /// Master on/off switch surfaced in Settings and Lock Screen AppIntent.
    var isBackgroundActive: Bool { camera.isActive }
    func setBackgroundActive(_ active: Bool, keepLiveActivityWhenPaused: Bool = false) {
        camera.setActive(active)
        if active {
            startLiveActivityIfPaired()
        } else if keepLiveActivityWhenPaused, camera.pairedCamera != nil {
            refreshLiveActivity(force: true)
        } else {
            liveActivity.end()
        }
    }

    /// Invoked from the Lock Screen / Dynamic Island Pause-Resume AppIntent button.
    func toggleBackgroundActiveFromIntent() {
        if camera.isActive {
            setBackgroundActive(false, keepLiveActivityWhenPaused: true)
        } else {
            setBackgroundActive(true)
        }
    }

    // MARK: Pairing surface

    func beginPairing() { camera.startPairingScan() }
    func endPairing() { camera.stopPairingScan() }

    func pair(with discovered: DiscoveredCamera) {
        camera.pair(with: discovered)
        startLiveActivityIfPaired()
    }

    func forgetCamera() {
        camera.forget()
        liveActivity.end()
    }

    // MARK: Live Activity

    private func syncLiveActivityOnLaunch() {
        guard let paired = camera.pairedCamera else { return }
        if camera.isActive {
            startLiveActivity(for: paired)
        } else {
            // Never spawn a fresh Live Activity on cold launch while paused,
            // but adopt and update any existing card left on the Lock Screen.
            adoptLiveActivityIfRunning(for: paired)
        }
    }

    private func startLiveActivityIfPaired() {
        guard camera.isActive, let paired = camera.pairedCamera else { return }
        startLiveActivity(for: paired)
    }

    private func startLiveActivity(for paired: PairedCamera) {
        let coord = liveActivityCoordinate
        liveActivity.start(
            cameraName: paired.displayName,
            brand: Self.activityBrand(for: paired.brand),
            modelTitle: CameraAssetCatalog.modelTitle(for: paired),
            status: Self.activityStatus(for: camera.state),
            latitude: coord?.latitude,
            longitude: coord?.longitude,
            altitude: location.location?.altitude,
            horizontalAccuracy: validAccuracy,
            placeName: location.placeName,
            lastSync: camera.lastSyncDate,
            syncCount: camera.syncCount
        )
    }

    private func adoptLiveActivityIfRunning(for paired: PairedCamera) {
        let coord = liveActivityCoordinate
        liveActivity.adoptIfRunning(
            cameraName: paired.displayName,
            brand: Self.activityBrand(for: paired.brand),
            modelTitle: CameraAssetCatalog.modelTitle(for: paired),
            status: Self.activityStatus(for: camera.state),
            latitude: coord?.latitude,
            longitude: coord?.longitude,
            altitude: location.location?.altitude,
            horizontalAccuracy: validAccuracy,
            placeName: location.placeName,
            lastSync: camera.lastSyncDate,
            syncCount: camera.syncCount
        )
    }

    private func refreshLiveActivity(force: Bool = false) {
        guard let paired = camera.pairedCamera else { return }
        let coord = liveActivityCoordinate
        liveActivity.update(
            cameraName: paired.displayName,
            brand: Self.activityBrand(for: paired.brand),
            modelTitle: CameraAssetCatalog.modelTitle(for: paired),
            status: Self.activityStatus(for: camera.state),
            latitude: coord?.latitude,
            longitude: coord?.longitude,
            altitude: location.location?.altitude,
            horizontalAccuracy: validAccuracy,
            placeName: location.placeName,
            lastSync: camera.lastSyncDate,
            syncCount: camera.syncCount,
            force: force
        )
    }

    private var liveActivityCoordinate: CLLocationCoordinate2D? {
        camera.lastSentCoordinate ?? location.location?.coordinate
    }

    private var validAccuracy: Double? {
        guard let acc = location.location?.horizontalAccuracy, acc > 0 else { return nil }
        return acc
    }

    private static func activityBrand(for brand: CameraBrand) -> GeotagActivityBrand {
        switch brand {
        case .fujifilm: return .fujifilm
        case .sony: return .sony
        case .canon: return .canon
        }
    }

    private static func activityStatus(for state: CameraConnectionState) -> GeotagActivityStatus {
        switch state {
        case .ready: return .ready
        case .searching: return .searching
        case .connecting, .handshaking: return .connecting
        case .disconnected: return .disconnected
        case .bluetoothOff: return .bluetoothOff
        case .unauthorized: return .unauthorized
        case .paused: return .paused
        case .noCamera: return .searching
        }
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

#if DEBUG
enum DebugScenario: String, CaseIterable, Identifiable {
    case live = "Live (Hardware)"
    case ready = "Connected & Tagging"
    case searching = "Looking for Camera"
    case disconnected = "Camera Away"
    case unpaired = "Unpaired"
    case paused = "Paused"
    case bluetoothOff = "Bluetooth Off"

    var id: String { rawValue }
}

extension AppModel {
    private static let debugCamera = PairedCamera(
        identifier: UUID(uuidString: "11111111-2222-3333-4444-555555555551")!,
        name: "X-E5",
        brand: .fujifilm,
        fujifilmVariant: .secure
    )

    private static func makeDebugLocation(age: TimeInterval = 2) -> CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 31.205830, longitude: 121.446120),
            altitude: 14.2,
            horizontalAccuracy: 5.0,
            verticalAccuracy: 4.0,
            timestamp: Date().addingTimeInterval(-age)
        )
    }

    func applyDebugScenario(_ scenario: DebugScenario) {
        debugScenario = scenario
        let coord = CLLocationCoordinate2D(latitude: 31.205830, longitude: 121.446120)

        switch scenario {
        case .live:
            location.applyDebugLocation(nil, placeName: nil)
            camera.applyDebugState(
                state: camera.pairedCamera == nil ? .noCamera : .disconnected,
                pairedCamera: PairedCameraStore.load(),
                lastSyncDate: nil,
                lastSentCoordinate: nil,
                syncCount: 0,
                isActive: PairedCameraStore.backgroundActive
            )
            logLines = []

        case .unpaired:
            camera.applyDebugState(
                state: .noCamera,
                pairedCamera: nil,
                lastSyncDate: nil,
                lastSentCoordinate: nil,
                syncCount: 0,
                isActive: true
            )
            location.applyDebugLocation(nil, placeName: nil, authorization: .notDetermined)
            logLines = []

        case .searching:
            camera.applyDebugState(
                state: .searching,
                pairedCamera: Self.debugCamera,
                lastSyncDate: Date().addingTimeInterval(-420),
                lastSentCoordinate: nil,
                syncCount: 12,
                isActive: true
            )
            location.applyDebugLocation(nil, placeName: nil, authorization: .authorizedAlways)
            logLines = [
                "[18:10:02] Restored paired camera: FUJIFILM X-E5",
                "[18:10:03] Searching for FUJIFILM X-E5 over BLE…",
            ]

        case .ready:
            let loc = Self.makeDebugLocation(age: 1)
            camera.applyDebugState(
                state: .ready,
                pairedCamera: Self.debugCamera,
                lastSyncDate: Date().addingTimeInterval(-3),
                lastSentCoordinate: coord,
                syncCount: 42,
                isActive: true
            )
            location.applyDebugLocation(
                loc,
                placeName: "Hengshan Rd 880, Xuhui",
                authorization: .authorizedAlways
            )
            logLines = [
                "[18:12:04] Connected to FUJIFILM X-E5 (Secure)",
                "[18:12:05] Handshake complete · Geotag interval 10s",
                "[18:14:21] Sent GPS 31.205830, 121.446120 (alt 14m)",
                "[18:16:33] Sent GPS 31.205830, 121.446120 (alt 14m)",
                "[18:18:45] Sent GPS 31.205830, 121.446120 (alt 14m)",
            ]

        case .disconnected:
            let loc = Self.makeDebugLocation(age: 920)
            camera.applyDebugState(
                state: .disconnected,
                pairedCamera: Self.debugCamera,
                lastSyncDate: Date().addingTimeInterval(-920),
                lastSentCoordinate: coord,
                syncCount: 42,
                isActive: true
            )
            location.applyDebugLocation(
                loc,
                placeName: "Hengshan Rd 880, Xuhui",
                authorization: .authorizedAlways
            )
            logLines = [
                "[18:03:11] Sent GPS 31.205830, 121.446120 (alt 14m)",
                "[18:05:40] Camera disconnected — waiting for auto-reconnect",
            ]

        case .paused:
            camera.applyDebugState(
                state: .paused,
                pairedCamera: Self.debugCamera,
                lastSyncDate: Date().addingTimeInterval(-1800),
                lastSentCoordinate: coord,
                syncCount: 42,
                isActive: false
            )
            location.applyDebugLocation(nil, placeName: nil, authorization: .authorizedAlways)
            logLines = [
                "[17:50:00] Koko paused by user",
            ]

        case .bluetoothOff:
            camera.applyDebugState(
                state: .bluetoothOff,
                pairedCamera: Self.debugCamera,
                lastSyncDate: nil,
                lastSentCoordinate: nil,
                syncCount: 0,
                isActive: true
            )
            location.applyDebugLocation(nil, placeName: nil, authorization: .authorizedWhenInUse)
            logLines = [
                "[18:15:00] Bluetooth powered off",
            ]
        }

        // Keep any running Live Activity in sync with DebugScenario selection.
        switch scenario {
        case .unpaired:
            liveActivity.end()
        case .live:
            if let paired = camera.pairedCamera, camera.isActive {
                startLiveActivity(for: paired)
            } else {
                liveActivity.end()
            }
        case .ready, .searching, .disconnected, .paused, .bluetoothOff:
            if let paired = camera.pairedCamera {
                startLiveActivity(for: paired)
            }
        }
    }

    func debugTriggerSyncPulse() {
        let jitterLat = Double.random(in: -0.00015...0.00015)
        let jitterLon = Double.random(in: -0.00015...0.00015)
        let coord = CLLocationCoordinate2D(
            latitude: 31.205830 + jitterLat,
            longitude: 121.446120 + jitterLon
        )
        let loc = CLLocation(
            coordinate: coord,
            altitude: 14.0 + Double.random(in: -1.5...1.5),
            horizontalAccuracy: Double.random(in: 3...8),
            verticalAccuracy: 4.0,
            timestamp: Date()
        )
        location.applyDebugLocation(loc, placeName: location.placeName ?? "Hengshan Rd 880, Xuhui")
        camera.debugRecordSync(coordinate: coord)
        appendLog(String(format: "Sent GPS %.6f, %.6f (alt %.0fm)", coord.latitude, coord.longitude, loc.altitude))
        refreshLiveActivity(force: true)
    }

    func debugToggleLocationAuth() {
        let next: CLAuthorizationStatus = location.authorization == .authorizedAlways
            ? .authorizedWhenInUse
            : .authorizedAlways
        location.applyDebugLocation(location.location, placeName: location.placeName, authorization: next)
    }
}
#endif
