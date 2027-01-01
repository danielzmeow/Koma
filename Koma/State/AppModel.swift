//
//  AppModel.swift
//  Koma
//
//  Top-level orchestrator: wires the Fujifilm BLE geotag & GATT service,
//  CoreLocation, Live Activity, Photo Transfer, and Studio services together.
//

import Combine
import CoreLocation
import Foundation
import FujiKit
import UIKit

@MainActor
final class ActivityLogStore: ObservableObject {
    @Published private(set) var lines: [String] = []

    func append(_ line: String) {
        let stamp = Self.timeFormatter.string(from: Date())
        lines.append("[\(stamp)] \(line)")
        if lines.count > 1000 { lines.removeFirst(lines.count - 1000) }
    }

    func replace(with newLines: [String]) {
        lines = newLines
    }

    func clear() {
        lines.removeAll()
    }

    @discardableResult
    func clearWithUndo() -> [String] {
        let snapshot = lines
        lines.removeAll()
        return snapshot
    }

    func restore(_ snapshot: [String]) {
        guard !snapshot.isEmpty else { return }
        let combined = snapshot + lines
        lines = combined.count > 1000 ? Array(combined.suffix(1000)) : combined
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let camera = GeotagCameraService()
    let shutter = BluetoothShutterService()
    let location = LocationService()
    let transfer = PhotoTransferService()
    let studio = CameraStudioService()
    let activityLog = ActivityLogStore()
    private let liveActivity = LiveActivityController()
    private var stationaryWindow = AcknowledgedStationaryWindow()
    private var teardownGeneration = 0

    @Published private(set) var isDemoMode: Bool = UserDefaults.standard.bool(forKey: AppModel.demoModeKey)

    private static let demoModeKey = "koma.demoMode"

    private var booted = false
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        GeotagIntentBridge.toggleHandler = { [weak self] in
            await self?.toggleBackgroundActiveFromIntent()
        }

        camera.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        shutter.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        location.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        transfer.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        studio.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
        liveActivity.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    func boot() {
        guard !booted else { return }
        booted = true

        camera.onPaired = { [weak self] in self?.startLiveActivityIfPaired() }
        camera.onShutterDriverChanged = { [weak self] driver in
            self?.shutter.attach(transport: driver)
        }
        camera.locationProvider = { [weak self] in self?.location.cameraLocation }
        camera.onLocationRequested = { [weak self] in self?.location.requestFixForCamera() ?? false }
        camera.onLog = { [weak self] line in self?.appendLog(line) }
        shutter.onLog = { [weak self] line in self?.appendLog(line) }
        location.onLog = { [weak self] line in self?.appendLog(line) }
        location.hasRunningLiveActivity = { [weak self] in self?.liveActivity.isRunning ?? false }
        location.hasAcknowledgedStationaryFix = { [weak self] date in
            self?.camera.lastAcknowledgedGeotag.map { $0.fix.timestamp >= date } ?? false
        }
        transfer.onLog = { [weak self] line in self?.appendLog(line) }
        studio.onLog = { [weak self] line in self?.appendLog(line) }
        transfer.onWillConnectUSB = { [weak self] in
            await self?.studio.closeAllSessions()
        }
        studio.onWillConnectUSB = { [weak self] in
            await self?.transfer.disconnectUSBIfNeeded()
        }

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
            .sink { [weak self] _ in Task { @MainActor in self?.refreshLiveActivity() } }
            .store(in: &cancellables)

        location.$stationaryUntil
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in Task { @MainActor in self?.refreshLiveActivity() } }
            .store(in: &cancellables)

        camera.$geotagAvailable
            .removeDuplicates()
            .sink { [weak self] isConnected in
                guard let self, !self.isDemoMode else { return }
                if isConnected { self.location.start() } else { self.location.stop() }
                self.reconcileLiveActivity(force: true)
            }
            .store(in: &cancellables)

        if isDemoMode {
            applyDemoMode(true)
        } else {
            camera.bootstrap()
            syncLiveActivityOnLaunch()
        }
    }

    func requestLocationPermission() {
        location.requestAuthorization()
    }

    func terminate() {
        shutter.safeReleaseOnInterrupt(reason: "app terminated")
        location.stop()
        transfer.disconnectWifi()
        studio.shutdownForTermination()
        camera.shutdownForTermination()
        liveActivity.endSynchronouslyForTermination()
    }

    func handleAppDidBecomeActive() {
        studio.handleAppDidBecomeActive()
        reconcileLiveActivity(force: true, allowStart: true)
    }

    func handleAppWillResignActive() {
        shutter.handleAppResignActive()
    }

    var isBackgroundActive: Bool { camera.isActive }
    var isLiveActivityRunning: Bool { liveActivity.isRunning }
    var areLiveActivitiesEnabled: Bool { liveActivity.areActivitiesEnabled }
    var liveActivityDismissalReason: LiveActivityDismissalReason? { liveActivity.dismissalReason }

    var shouldShowLiveActivityRestoreBanner: Bool {
        camera.isActive
            && camera.pairedCamera != nil
            && !liveActivity.isRunning
            && liveActivity.dismissalReason == .external
    }

    func setBackgroundActive(_ active: Bool) {
        teardownGeneration += 1
        let generation = teardownGeneration
        if !active {
            location.stop()
            if transfer.wifiPhase == .wakingBLE { transfer.disconnectWifi() }
            if shutter.needsWireRelease && !isDemoMode {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.shutter.releaseAndReset()
                    guard self.teardownGeneration == generation else { return }
                    self.finishSetBackgroundActive(false)
                }
                return
            }
            shutter.safeReleaseOnInterrupt(reason: "camera paused")
        }
        finishSetBackgroundActive(active)
    }

    private func finishSetBackgroundActive(_ active: Bool) {
        camera.setActive(active)
        if isDemoMode {
            shutter.setDemoConnected(active)
        }
        liveActivity.resetDismissalState()
        if active {
            startLiveActivityIfPaired()
        } else {
            liveActivity.end()
        }
    }

    func toggleBackgroundActive() {
        setBackgroundActive(!isBackgroundActive)
    }

    func retryCameraConnection() {
        guard !isDemoMode, camera.pairedCamera != nil else { return }
        guard camera.state == .disconnected || camera.state == .paused else { return }
        if !isBackgroundActive {
            setBackgroundActive(true)
        } else {
            camera.retryConnection()
            startLiveActivityIfPaired()
        }
    }

    func toggleBackgroundActiveFromIntent() async {
        let next = !camera.isActive
        if !next {
            teardownGeneration += 1
            let generation = teardownGeneration
            location.stop()
            if transfer.wifiPhase == .wakingBLE { transfer.disconnectWifi() }
            if shutter.needsWireRelease && !isDemoMode {
                await shutter.releaseAndReset()
                guard teardownGeneration == generation else { return }
            } else {
                shutter.safeReleaseOnInterrupt(reason: "camera paused")
            }
            finishSetBackgroundActive(false)
            await liveActivity.waitForPendingEnds()
        } else {
            setBackgroundActive(true)
        }
    }

    @discardableResult
    func restoreLiveActivity() -> Bool {
        guard camera.isActive, let paired = camera.pairedCamera else { return false }
        return liveActivity.restore(liveActivityState(for: paired))
    }

    func setLiveActivityEnabled(_ enabled: Bool) {
        guard camera.isActive, let paired = camera.pairedCamera else {
            liveActivity.end()
            return
        }
        if enabled {
            _ = liveActivity.restore(liveActivityState(for: paired))
        } else {
            liveActivity.dismissByUser()
        }
    }

    // MARK: Pairing surface

    func beginPairing() { camera.startPairingScan() }
    func endPairing() { camera.stopPairingScan() }

    func pair(with discovered: DiscoveredCamera) {
        teardownGeneration += 1
        let generation = teardownGeneration
        if shutter.needsWireRelease && !isDemoMode {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.shutter.releaseAndReset()
                guard self.teardownGeneration == generation else { return }
                self.transfer.disconnectWifi()
                self.camera.pair(with: discovered)
            }
            return
        }
        shutter.safeReleaseOnInterrupt(reason: "pairing new camera")
        transfer.disconnectWifi()
        camera.pair(with: discovered)
    }

    func forgetCamera() {
        guard !isDemoMode else { return }
        teardownGeneration += 1
        let generation = teardownGeneration
        if shutter.needsWireRelease {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.shutter.releaseAndReset()
                guard self.teardownGeneration == generation else { return }
                self.finishForgetCamera()
            }
            return
        }
        shutter.safeReleaseOnInterrupt(reason: "camera forgotten")
        finishForgetCamera()
    }

    private func finishForgetCamera() {
        transfer.disconnectWifi()
        transfer.clearLastWifiCredentials()
        camera.forget()
        liveActivity.end()
    }

    // MARK: Convenience bridges using Koma's shared BLE GATT link

    func startWifiTransfer(skipBLEWake: Bool = false, manualSSID: String? = nil, manualPassword: String = "") {
        if skipBLEWake {
            let name = camera.registration?.clientName ?? PairedCameraStore.identityName
            let ssid = manualSSID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let credentials = ssid.isEmpty ? nil : CameraWifiCredentials(ssid: ssid, password: manualPassword)
            transfer.connectWifi(.manual(credentials, clientName: name))
        } else if let registration = camera.registration {
            if shutter.needsWireRelease {
                let generation = teardownGeneration
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.shutter.releaseAndReset()
                    guard self.teardownGeneration == generation else { return }
                    if let currentRegistration = self.camera.registration {
                        self.transfer.connectWifi(.bluetooth(currentRegistration))
                    } else {
                        self.transfer.lastError = String(localized: "Bluetooth disconnected")
                    }
                }
            } else {
                shutter.cancelPendingTimers()
                transfer.connectWifi(.bluetooth(registration))
            }
        } else {
            transfer.lastError = String(localized: "Bluetooth disconnected")
        }
    }

    func startBLESettingsBackup() {
        let name = camera.reportedModel ?? camera.pairedCamera?.name ?? "FUJIFILM"
        if shutter.needsWireRelease {
            let generation = teardownGeneration
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.shutter.releaseAndReset()
                guard self.teardownGeneration == generation else { return }
                self.studio.backupSettingsOverBLE(using: self.camera.registration, cameraName: name)
            }
        } else {
            shutter.cancelPendingTimers()
            studio.backupSettingsOverBLE(using: camera.registration, cameraName: name)
        }
    }

    // MARK: Live Activity

    private var isForegroundActive: Bool {
        UIApplication.shared.applicationState == .active
    }

    private func syncLiveActivityOnLaunch() {
        reconcileLiveActivity(force: true, allowStart: isForegroundActive)
    }

    private func startLiveActivityIfPaired() {
        liveActivity.resetDismissalState()
        guard camera.isActive, let paired = camera.pairedCamera else {
            liveActivity.end()
            return
        }
        guard isForegroundActive else {
            liveActivity.adoptIfRunning(liveActivityState(for: paired))
            return
        }
        _ = liveActivity.start(liveActivityState(for: paired))
    }

    private func refreshLiveActivity(force: Bool = false) {
        reconcileLiveActivity(force: force, allowStart: isForegroundActive)
    }

    private func reconcileLiveActivity(force: Bool = false, allowStart: Bool? = nil) {
        let shouldRun = camera.isActive && camera.pairedCamera != nil
        let state = camera.pairedCamera.map { liveActivityState(for: $0) }
        liveActivity.reconcile(
            shouldBeRunning: shouldRun,
            allowStart: allowStart ?? isForegroundActive,
            state: state,
            force: force
        )
    }

    private func liveActivityState(for paired: PairedCamera) -> GeotagActivityAttributes.ContentState {
        let acknowledged = camera.lastAcknowledgedGeotag
        let fix = acknowledged?.fix
        stationaryWindow.update(
            plannedUntil: location.stationaryUntil,
            supportingFixAt: location.stationaryFixDate,
            acknowledgedFixAt: fix?.timestamp
        )
        let placeName: String?
        if let fix, let current = location.location, fix.distance(from: current) < 300 {
            placeName = location.placeName
        } else {
            placeName = nil
        }

        return GeotagActivityAttributes.ContentState(
            cameraName: paired.displayName,
            modelTitle: CameraAssetCatalog.modelTitle(for: paired),
            status: activityStatus(for: camera.state),
            latitude: fix?.coordinate.latitude,
            longitude: fix?.coordinate.longitude,
            altitude: fix?.altitude,
            horizontalAccuracy: fix?.horizontalAccuracy,
            placeName: placeName,
            lastSync: acknowledged?.receivedAt,
            fixTimestamp: fix?.timestamp,
            stationaryUntil: stationaryWindow.deadline,
            syncCount: camera.syncCount
        )
    }

    func gpsQuality(at date: Date = .now) -> GPSQuality {
        let acknowledged = camera.lastAcknowledgedGeotag
        return GPSQuality(
            sync: acknowledged?.receivedAt,
            fix: acknowledged?.fix.timestamp,
            accuracy: acknowledged?.fix.horizontalAccuracy,
            stationaryUntil: stationaryWindow.deadline,
            now: date
        )
    }

    private func activityStatus(for state: CameraConnectionState) -> GeotagActivityStatus {
        switch state {
        case .ready: return camera.geotagAvailable || isDemoMode ? .ready : .gpsUnavailable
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
        activityLog.append(line)
    }
    // MARK: Demo Mode

    private static let demoCamera = PairedCamera(
        identifier: UUID(uuidString: "11111111-2222-3333-4444-555555555551")!,
        name: "X-E5",
        fujifilmVariant: .secure
    )

    func setDemoMode(_ enabled: Bool) {
        guard isDemoMode != enabled else { return }
        isDemoMode = enabled
        UserDefaults.standard.set(enabled, forKey: Self.demoModeKey)
        applyDemoMode(enabled)
    }

    private func applyDemoMode(_ enabled: Bool) {
        transfer.disconnectWifi()
        transfer.clearLastWifiCredentials()
        if enabled {
            location.stop()
            let coord = CLLocationCoordinate2D(latitude: 31.205830, longitude: 121.446120)
            let demoReceivedAt = Date().addingTimeInterval(-3)
            let loc = CLLocation(
                coordinate: coord,
                altitude: 14.2,
                horizontalAccuracy: 5.0,
                verticalAccuracy: 4.0,
                timestamp: demoReceivedAt.addingTimeInterval(-1)
            )
            camera.applyDemoState(
                state: .ready,
                pairedCamera: Self.demoCamera,
                lastAcknowledgedGeotag: .init(fix: loc, receivedAt: demoReceivedAt),
                syncCount: 42,
                isActive: true
            )
            shutter.setDemoConnected(true)
            location.applyDemoLocation(
                loc,
                placeName: String(localized: "Hengshan Rd 880, Xuhui"),
                authorization: .authorizedAlways
            )
            transfer.loadSampleFrames()
            studio.connectDemoSlots()
            activityLog.replace(with: [
                "[Demo] Connected to FUJIFILM X-E5 (Secure)",
                "[Demo] Handshake complete · Geotag interval 10s",
                "[Demo] Sent GPS 31.205830, 121.446120 (alt 14m)",
                "[Demo] Loaded 6 sample frames & C1–C7 demo slots",
            ])
            liveActivity.resetDismissalState()
            reconcileLiveActivity(force: true)
        } else {
            shutter.setDemoConnected(false)
            location.stop()
            location.applyDemoLocation(nil, placeName: nil)
            let saved = PairedCameraStore.load()
            camera.applyDemoState(
                state: saved == nil ? .noCamera : .disconnected,
                pairedCamera: saved,
                lastAcknowledgedGeotag: nil,
                syncCount: 0,
                isActive: PairedCameraStore.backgroundActive
            )
            transfer.clearSampleFrames()
            Task { await studio.disconnectUSBRecipes() }
            activityLog.replace(with: [])
            camera.bootstrap()
            syncLiveActivityOnLaunch()
        }
    }
}
