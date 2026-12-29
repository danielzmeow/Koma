//
//  PhotoTransferService.swift
//  Koma
//
//  Unified photo & video transfer engine backed by FujiKit:
//   - Camera Wi-Fi (BLE wake via Koma's shared GATTClient → NEHotspotConfiguration → ReadOnlyPTP)
//   - USB-C Card Reader (ImageCaptureFileSource — includes .RAF RAWs on iPhone/iPad USB-C)
//   - External SD Card / Files Folder (FolderSource)
//   - Apple Photos Fujifilm Archive (PhotoLibrarySource)
//  Plus local library browsing with FujiKit ExifReader & ShotLook film-simulation decoding.
//

import Combine
import Foundation
import FujiKit
import ImageIO
#if canImport(Photos)
@preconcurrency import Photos
#endif
#if os(iOS)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import UniformTypeIdentifiers

#if os(iOS)
typealias WifiBackgroundExpiration = @MainActor @Sendable () -> Void

@MainActor
struct WifiIdleTimer {
    let isDisabled: @MainActor () -> Bool
    let setDisabled: @MainActor (Bool) -> Void

    static var live: WifiIdleTimer {
        WifiIdleTimer(
            isDisabled: { UIApplication.shared.isIdleTimerDisabled },
            setDisabled: { UIApplication.shared.isIdleTimerDisabled = $0 }
        )
    }
}

@MainActor
struct WifiBackgroundTask {
    let begin: @MainActor (@escaping WifiBackgroundExpiration) -> AnyHashable
    let end: @MainActor (AnyHashable) -> Void

    static var live: WifiBackgroundTask {
        WifiBackgroundTask(
            begin: { expiration in
                let id = UIApplication.shared.beginBackgroundTask(withName: "Koma WiFi Import") {
                    expiration()
                }
                return AnyHashable(id)
            },
            end: { token in
                guard let id = token.base as? UIBackgroundTaskIdentifier, id != .invalid else { return }
                UIApplication.shared.endBackgroundTask(id)
            }
        )
    }
}

@MainActor
private final class WifiBackgroundTaskHandle {
    private var token: AnyHashable?
    private var ended = false

    func setToken(_ token: AnyHashable, scheduler: WifiBackgroundTask) {
        guard !ended else {
            scheduler.end(token)
            return
        }
        self.token = token
    }

    func finish(scheduler: WifiBackgroundTask) {
        guard !ended else { return }
        ended = true
        guard let token else { return }
        self.token = nil
        scheduler.end(token)
    }
}
#endif

enum TransferRouteOption: String, CaseIterable, Identifiable {
    #if os(iOS)
    case wifi = "Wi-Fi"
    #endif
    case usb = "USB-C"
    case folder = "Folder"
    case photos = "Photos"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        #if os(iOS)
        case .wifi: return "wifi"
        #endif
        case .usb: return "cable.connector"
        case .folder: return "folder"
        case .photos: return "photo.on.rectangle"
        }
    }

    var subtitle: String {
        switch self {
        #if os(iOS)
        case .wifi: return String(localized: "BLE wake + PTP/IP (JPEG & Video)")
        #endif
        case .usb: return String(localized: "USB-C Card Reader (RAW + JPEG)")
        case .folder: return String(localized: "SD Card Reader / Files Folder")
        case .photos: return String(localized: "Scan Fujifilm shots in Photos")
        }
    }
}

enum WifiConnectionPhase: Equatable {
    case idle
    case wakingBLE
    case joiningWifi(String)
    case connectingPTP
    case connectingUSB
    case connected(cameraName: String, count: Int)
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .wakingBLE, .joiningWifi, .connectingPTP, .connectingUSB: return true
        default: return false
        }
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }
}

struct ImportedPhoto: Identifiable, Hashable {
    let id: String
    let url: URL
    let thumbnailURL: URL?
    let fileName: String
    let day: String
    let kind: ImportFileKind
    let fileSize: Int
    let cameraModel: String?
    let route: String?
    let exif: ExifInfo?
    let look: ShotLook
    var metadata = PhotoMetadata()

    static func == (lhs: ImportedPhoto, rhs: ImportedPhoto) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    var canSaveToPhotos: Bool {
        [.jpeg, .heif, .movie].contains(kind)
    }

    var filmSimulationLabel: String? {
        switch look {
        case .filmSimulation(let sim): return sim.rawValue
        case .unknownCode: return look.label
        case .notRecorded: return nil
        }
    }
}

struct ImportedDayGroup: Identifiable, Hashable {
    let day: String
    let photos: [ImportedPhoto]

    var id: String { day }
}

@MainActor
final class PhotoTransferService: ObservableObject {
    // MARK: Library location

    static var libraryRoot: URL {
        #if os(macOS)
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            let realHome = URL(fileURLWithPath: String(cString: dir), isDirectory: true)
            return realHome
                .appendingPathComponent("Pictures", isDirectory: true)
                .appendingPathComponent("Koma", isDirectory: true)
        }
        return FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Koma", isDirectory: true)
        #else
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Koma", isDirectory: true)
        #endif
    }

    let library = ImportLibrary(root: PhotoTransferService.libraryRoot)

    // MARK: Published state

    #if os(iOS)
    @Published var selectedRoute: TransferRouteOption = .wifi
    #else
    @Published var selectedRoute: TransferRouteOption = .usb
    #endif
    enum ConnectionMethod { case usb, manualWifi, bluetooth }
    private(set) var failedConnectionMethod: ConnectionMethod?
    @Published private(set) var wifiPhase: WifiConnectionPhase = .idle
    @Published private(set) var cameraPrompt: String?
    #if os(iOS)
    @Published private(set) var wifiCredentials: CameraWifiCredentials?
    @Published private(set) var lastWifiCredentials: CameraWifiCredentials?
    @Published var photoSize: PhotoSize = .original
    #endif
    @Published var includeMovies = false
    @Published var includeRAW = true
    @Published var lastCountLimit: Int? = 30
    #if os(iOS)
    @Published var autoSaveToPhotos: Bool = PairedCameraStore.autoSaveToPhotos {
        didSet { PairedCameraStore.autoSaveToPhotos = autoSaveToPhotos }
    }
    #endif

    // Active camera browse session (Wi-Fi or USB-C)
    @Published private(set) var remoteItems: [ImportItem] = [] {
        didSet {
            remoteFrames = PhotoFrame.group(remoteItems, kind: { $0.kind }) {
                [$0.camera ?? "", $0.stem, $0.captured?.iso ?? ""].joined(separator: "|")
            }
        }
    }
    private(set) var remoteFrames: [PhotoFrame<ImportItem>] = []
    @Published private(set) var thumbnails: [String: Data] = [:]
    @Published private(set) var thumbnailImages: [String: KomaImage] = [:]
    @Published var selectedItemIDs: Set<String> = []
    @Published private(set) var isImporting = false
    private var importRoute: ImportRoute?
    @Published private(set) var statusMessage: String?
    @Published private(set) var downloadProgress: Double = 0
    @Published private(set) var currentFileLabel: String?
    @Published private(set) var lastSummary: ImportSummary?
    @Published var lastError: String?

    // Local imported library
    @Published private(set) var importedDays: [ImportedDayGroup] = [] {
        didSet {
            frames = LocalFrame.group(importedDays.flatMap(\.photos), kind: { $0.kind }) {
                [$0.day, $0.cameraModel ?? "", $0.url.deletingPathExtension().lastPathComponent.uppercased(),
                 $0.exif?.captured?.iso ?? ""].joined(separator: "|")
            }
        }
    }
    private(set) var frames: [LocalFrame] = []

    // Local gallery multi-select state (shared with CameraStatusAccessoryBar on iOS 26+)
    @Published var isSelectingLocal = false
    @Published var selectedLocalIDs: Set<String> = []
    @Published var isSavingLocal = false
    var onSaveSelectedLocal: (() -> Void)?
    var onDeleteSelectedLocal: (() -> Void)?

    var selectedLocalFrames: [LocalFrame] {
        frames.filter { selectedLocalIDs.contains($0.id) }
    }
    @Published private(set) var resultText: String? {
        didSet {
            if let resultText, !resultText.isEmpty {
                resultEventID = UUID()
            } else {
                resultEventID = nil
            }
        }
    }
    @Published private(set) var resultEventID: UUID?
    @Published private(set) var galleryOpenTrigger: UUID?
    @Published var isCameraGalleryPresented = false
    @Published private(set) var retryFailed: (() -> Void)?

    private var pendingOpenGallery = false

    func requestOpenGallery() {
        pendingOpenGallery = true
        galleryOpenTrigger = UUID()
    }

    func consumePendingOpenGallery() -> Bool {
        guard pendingOpenGallery else { return false }
        pendingOpenGallery = false
        return true
    }
    private var libraryScan: Task<Void, Never>?
    @Published private(set) var isLoadingLibrary = false

    var onLog: ((String) -> Void)?
    /// Invoked right before opening a USB card-reader session so Studio can close any active USB RAW CONV. session.
    var onWillConnectUSB: (@MainActor () async -> Void)?

    // Active transport handles
    #if os(iOS)
    private let network: CameraWifiSession.Network
    private let idleTimer: WifiIdleTimer
    private let backgroundTask: WifiBackgroundTask
    private let wifiKeepAliveInterval: Duration
    private let wifiKeepAliveProbe: WifiKeepAliveProbe
    private var savedIdleTimerDisabled: Bool?
    private var wifiBackgroundTask: WifiBackgroundTaskHandle?
    private var wifi: CameraWifiSession?
    #endif
    private var activeUSBSource: KomaUSBPhotoSource?
    private var activeTask: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var thumbnailQueue: [ImportItem] = []
    private var queuedThumbIDs: Set<String> = []
    private var thumbnailTask: Task<Void, Never>?

    #if os(iOS)
    init(
        network: CameraWifiSession.Network = .init(),
        idleTimer: WifiIdleTimer? = nil,
        backgroundTask: WifiBackgroundTask? = nil,
        wifiKeepAliveInterval: Duration = .seconds(4),
        wifiKeepAliveProbe: @escaping WifiKeepAliveProbe = WifiKeepAlive.probe
    ) {
        self.network = network
        self.idleTimer = idleTimer ?? .live
        self.backgroundTask = backgroundTask ?? .live
        self.wifiKeepAliveInterval = wifiKeepAliveInterval
        self.wifiKeepAliveProbe = wifiKeepAliveProbe
        reloadLibrary()
    }
    #else
    init() {
        reloadLibrary()
    }
    #endif

    // MARK: - Camera galleries

    #if os(iOS)
    func connectWifi(_ access: CameraWifiSession.Access) {
        guard !isImporting else { return }
        disconnectCamera()
        lastError = nil
        holdScreenAwake()
        let session = CameraWifiSession(
            network: network,
            keepAliveInterval: wifiKeepAliveInterval,
            keepAliveProbe: wifiKeepAliveProbe
        )
        wifi = session
        let sessionID = session.id
        switch access {
        case .bluetooth:
            wifiPhase = .wakingBLE
            statusMessage = String(localized: "Waking camera Wi-Fi over Bluetooth…")
        case .manual(let creds, _):
            wifiPhase = creds.map { .joiningWifi($0.ssid) } ?? .connectingPTP
        }

        activeTask = Task { [weak self, closing] in
            await closing?.value
            guard let self, !Task.isCancelled else { return }
            await self.onWillConnectUSB?()
            guard !Task.isCancelled else { return }
            do {
                let credentials: CameraWifiCredentials?
                let name: String
                switch access {
                case .bluetooth(let registration):
                    credentials = try await registration.wakeWifi()
                    try Task.checkCancellation()
                    self.wifiCredentials = credentials
                    self.lastWifiCredentials = credentials
                    name = registration.clientName
                case .manual(let manual, let clientName):
                    credentials = manual
                    if let manual {
                        self.lastWifiCredentials = manual
                    }
                    name = FujifilmProtocol.clientName(clientName)
                }
                if let credentials {
                    self.wifiPhase = .joiningWifi(credentials.ssid)
                    self.statusMessage = String(localized: "Joining \(credentials.ssid)…")
                }
                let gallery = try await session.open(
                    credentials: credentials, clientName: name, photoSize: self.photoSize,
                    onConnecting: {
                        self.wifiPhase = .connectingPTP
                        self.statusMessage = String(localized: "Connecting to camera gallery…")
                    },
                    prompt: { [weak self] prompt in
                        guard let self, self.wifi?.id == sessionID,
                              self.wifiPhase == .connectingPTP, !self.listing else { return }
                        self.cameraPrompt = prompt
                    }
                )
                try Task.checkCancellation()
                guard let camera = session.camera else { throw CancellationError() }
                self.listing = true
                self.cameraPrompt = nil
                self.statusMessage = String(localized: "Listing photos…")
                let items = try await camera.list(hint: ListHint(since: nil, last: self.lastCountLimit))
                try Task.checkCancellation()
                self.showGallery(items, name: gallery.cameraName ?? "FUJIFILM")
                session.startKeepAlive(
                    isBusy: { [weak self] in self?.isWifiSessionBusy ?? true },
                    onRemoteExit: { [weak self] in self?.wifiSessionDidExit(sessionID) }
                )
            } catch {
                guard self.wifi === session else { return }
                switch access {
                case .manual: self.connectionFailed(error, method: .manualWifi)
                case .bluetooth: self.connectionFailed(error, method: .bluetooth)
                }
            }
        }
    }
    #endif

    func connectUSB() {
        guard !isImporting else { return }
        disconnectCamera()
        lastError = nil
        wifiPhase = .connectingUSB
        statusMessage = String(localized: "Waiting for camera in USB CARD READER mode…")
        let source = KomaUSBPhotoSource()
        source.trace = { [weak self] msg in
            Task { @MainActor [weak self] in self?.log(msg) }
        }
        source.setDisconnectHandler { [weak self, weak source] reason in
            Task { @MainActor [weak self, weak source] in
                guard let self, let source, self.activeUSBSource === source else { return }
                self.log("USB card reader disconnected: \(reason)")
                self.disconnectCamera()
            }
        }
        activeUSBSource = source
        activeTask = Task { [weak self, closing] in
            await closing?.value
            guard let self, !Task.isCancelled else { return }
            await self.onWillConnectUSB?()
            guard !Task.isCancelled else { return }
            do {
                try await source.connect()
                try Task.checkCancellation()
                let items = try await source.list(hint: ListHint(since: nil, last: self.lastCountLimit))
                try Task.checkCancellation()
                self.showGallery(items, name: source.cameraName ?? "FUJIFILM USB")
            } catch {
                guard self.activeUSBSource === source else {
                    await source.close()
                    return
                }
                self.connectionFailed(error, method: .usb)
            }
        }
    }

    #if os(iOS)
    private var isWifiSessionBusy: Bool {
        (isImporting && importRoute == .wifi)
            || thumbnailTask != nil
            || !thumbnailQueue.isEmpty
            || !queuedThumbIDs.isEmpty
    }

    private func wifiSessionDidExit(_ sessionID: UUID) {
        guard let wifi, wifi.id == sessionID else { return }
        log("Camera left Wi-Fi")
        disconnectCamera()
        KomaNoticeCenter.shared.showWarning(String(localized: "Camera disconnected from Wi-Fi"))
    }

    private func holdScreenAwake() {
        guard savedIdleTimerDisabled == nil else { return }
        let previous = idleTimer.isDisabled()
        savedIdleTimerDisabled = previous
        if !previous { idleTimer.setDisabled(true) }
    }

    private func restoreScreenAwake() {
        guard let previous = savedIdleTimerDisabled else { return }
        savedIdleTimerDisabled = nil
        idleTimer.setDisabled(previous)
    }

    @discardableResult
    private func beginWifiImportBackgroundTask() -> Bool {
        guard !Task.isCancelled, wifi != nil else { return false }
        guard wifiBackgroundTask == nil else { return false }
        let handle = WifiBackgroundTaskHandle()
        wifiBackgroundTask = handle
        let token = backgroundTask.begin { [weak self, weak handle] in
            guard let self, let handle, self.wifiBackgroundTask === handle else { return }
            self.log("Wi-Fi import background time expired; cancelling")
            handle.finish(scheduler: self.backgroundTask)
            self.wifiBackgroundTask = nil
            self.activeTask?.cancel()
        }
        handle.setToken(token, scheduler: backgroundTask)
        return true
    }

    private func endWifiImportBackgroundTask() {
        guard let handle = wifiBackgroundTask else { return }
        wifiBackgroundTask = nil
        handle.finish(scheduler: backgroundTask)
    }
    #endif

    private var listing = false

    private func showGallery(_ items: [ImportItem], name: String) {
        let filtered = items.filter { item in
            switch item.kind {
            case .jpeg, .heif: return true
            case .raw: return activeUSBSource != nil && includeRAW
            case .movie: return includeMovies
            case .other: return false
            }
        }.sorted { a, b in
            switch (a.captured, b.captured) {
            case let (x?, y?) where x != y: return x > y
            default: return a.name > b.name
            }
        }
        remoteItems = lastCountLimit.map { Array(filtered.prefix(max(0, $0))) } ?? filtered
        wifiPhase = .connected(cameraName: name, count: remoteItems.count)
        statusMessage = String(localized: "\(remoteItems.count) items ready on \(name)")
        log("Gallery connected: \(name), \(remoteItems.count) items")
    }

    private func connectionFailed(_ error: Error, method: ConnectionMethod) {
        disconnectCamera()
        guard !(error is CancellationError) else { return }
        let message = CameraStudioService.describeError(error)
        failedConnectionMethod = method
        wifiPhase = .failed(message)
        lastError = message
        log("Gallery connection failed: \(message)")
    }

    // MARK: - Thumbnails & Selective Download (Serialized via FujiKit PhotoImporter)

    func loadThumbnailIfNeeded(for item: ImportItem) {
        guard !isImporting else { return }
        guard thumbnails[item.id] == nil, !queuedThumbIDs.contains(item.id) else { return }
        guard currentCameraSource != nil else { return }
        queuedThumbIDs.insert(item.id)
        thumbnailQueue.append(item)
        pumpThumbnailQueueIfNeeded()
    }

    private func pumpThumbnailQueueIfNeeded() {
        guard thumbnailTask == nil, !isImporting, !thumbnailQueue.isEmpty else { return }
        guard let source = currentCameraSource else {
            clearThumbnailQueue()
            return
        }
        // FujiPTPIPTransport allows one command on the wire at a time; fetch thumbnails
        // strictly sequentially so concurrent cells never trip wireBusy/reconnect loops.
        thumbnailTask = Task { [weak self] in
            defer {
                if self?.currentCameraSource === source { self?.thumbnailTask = nil }
            }
            while !Task.isCancelled {
                guard let self, !self.isImporting, !self.thumbnailQueue.isEmpty else { break }
                let item = self.thumbnailQueue.removeFirst()
                defer {
                    if self.currentCameraSource === source { self.queuedThumbIDs.remove(item.id) }
                }
                if self.thumbnails[item.id] != nil { continue }
                do {
                    if let data = try await source.thumbnail(for: item), !data.isEmpty, !Task.isCancelled {
                        let image = await Task.detached(priority: .utility) { KomaImage(data: data) }.value
                        if !Task.isCancelled {
                            self.thumbnails[item.id] = data
                            if let image {
                                self.thumbnailImages[item.id] = image
                            }
                        }
                    }
                } catch let error as ImportError where source.route == .wifi && error.isLinkFailure {
                    guard !Task.isCancelled, self.currentCameraSource === source else { break }
                    self.log("Wi-Fi thumbnail link failure; closing gallery: \(error)")
                    self.disconnectCamera()
                    break
                } catch {
                    // On Wi-Fi, only a lost link ends the gallery; other thumbnail failures leave the rest queued.
                }
            }
        }
    }

    private func finishInFlightThumbnail() async {
        // isImporting prevents the queue from starting another thumbnail. Cancelling
        // the current PTP/IP request would close the connection needed for import.
        await thumbnailTask?.value
    }

    private func clearThumbnailQueue() {
        thumbnailTask?.cancel()
        thumbnailTask = nil
        thumbnailQueue.removeAll()
        queuedThumbIDs.removeAll()
    }

    func toggleSelection(_ item: ImportItem) {
        if selectedItemIDs.contains(item.id) {
            selectedItemIDs.remove(item.id)
        } else {
            selectedItemIDs.insert(item.id)
        }
    }

    func selectAllRemote() {
        selectedItemIDs = Set(remoteItems.map(\.id))
    }

    func clearSelection() {
        selectedItemIDs.removeAll()
    }

    #if os(iOS)
    func updatePhotoSize(_ size: PhotoSize) {
        photoSize = size
        if let camera = wifi?.camera {
            Task { await camera.setPhotoSize(size) }
        }
    }
    #endif

    func downloadSelected() {
        let targets = remoteItems.filter { selectedItemIDs.contains($0.id) }
        guard !targets.isEmpty, let source = currentCameraSource else { return }
        importSubset(targets, from: source, folder: nil, clearSelectionOnSuccess: true)
    }

    // Quick actions delegate straight to FujiKit's PhotoImporter across the whole card.
    func importNew(todayOnly: Bool) {
        guard let source = currentCameraSource, !isImporting else { return }
        cancelActiveOperation()
        importRoute = source.route
        isImporting = true
        lastSummary = nil
        resultText = nil
        retryFailed = nil
        lastError = nil
        downloadProgress = 0
        currentFileLabel = nil
        statusMessage = String(localized: "Checking camera…")

        let opts = ImportOptions(
            since: todayOnly ? ImportDay.today() : nil,
            thumbnails: true,
            includeRAW: activeUSBSource != nil && includeRAW,
            includeHEIF: true,
            includeMovies: includeMovies,
            includeUndated: !todayOnly,
            last: nil
        )

        activeTask = Task { [weak self] in
            guard let self else { return }
            #if os(iOS)
            let holdsBackgroundTask = source.route == .wifi && self.beginWifiImportBackgroundTask()
            #endif
            defer {
                #if os(iOS)
                if holdsBackgroundTask { self.endWifiImportBackgroundTask() }
                #endif
                self.importRoute = nil
                self.isImporting = false
                self.currentFileLabel = nil
                self.pumpThumbnailQueueIfNeeded()
            }
            await self.finishInFlightThumbnail()
            await self.runImporter(source: source, options: opts)
        }
    }

    private func importSubset(
        _ items: [ImportItem],
        from source: any PhotoSource,
        folder: URL?,
        clearSelectionOnSuccess: Bool
    ) {
        guard !items.isEmpty, !isImporting else { return }
        cancelActiveOperation()
        importRoute = source.route
        isImporting = true
        lastSummary = nil
        resultText = nil
        retryFailed = nil
        lastError = nil
        downloadProgress = 0
        currentFileLabel = nil

        let opts = ImportOptions(
            since: nil,
            thumbnails: true,
            includeRAW: true,
            includeHEIF: true,
            includeMovies: true,
            includeUndated: true,
            last: nil
        )

        activeTask = Task { [weak self] in
            guard let self else { return }
            #if os(iOS)
            let holdsBackgroundTask = source.route == .wifi && self.beginWifiImportBackgroundTask()
            #endif
            defer {
                #if os(iOS)
                if holdsBackgroundTask { self.endWifiImportBackgroundTask() }
                #endif
                self.importRoute = nil
                self.isImporting = false
                self.currentFileLabel = nil
                self.pumpThumbnailQueueIfNeeded()
            }
            await self.finishInFlightThumbnail()
            let subset = SelectedItemsPhotoSource(wrapping: source, items: items, cachedThumbnails: self.thumbnails)
            let scoped = folder?.startAccessingSecurityScopedResource() == true
            defer {
                if scoped { folder?.stopAccessingSecurityScopedResource() }
            }

            let failed = await self.runImporter(source: subset, options: opts, retryUnderlying: source, folder: folder)
            if clearSelectionOnSuccess, self.currentCameraSource === source {
                let failedIDs = Set(failed.map(\.id))
                self.selectedItemIDs = failedIDs.intersection(self.remoteItems.map(\.id))
            }
        }
    }

    private func finishBatch(saved: Int, skipped: Int, failed: Int, cancelled: Bool) {
        let counts = String(localized: "\(saved) imported · \(skipped) skipped · \(failed) failed")
        resultText = cancelled ? String(localized: "Stopped · \(counts)") : counts
        statusMessage = resultText
    }

    // MARK: - Folder (SD Card / Files) & Apple Photos Batch Import

    func importFromFolder(_ folderURL: URL) {
        guard !isImporting else { return }
        cancelActiveOperation()
        importRoute = .folder
        isImporting = true
        lastSummary = nil
        resultText = nil
        retryFailed = nil
        lastError = nil
        downloadProgress = 0

        activeTask = Task { [weak self] in
            guard let self else { return }
            let accessed = folderURL.startAccessingSecurityScopedResource()
            defer {
                if accessed { folderURL.stopAccessingSecurityScopedResource() }
                self.importRoute = nil
                self.isImporting = false
                self.currentFileLabel = nil
            }

            let source = FolderSource(root: folderURL)
            let opts = ImportOptions(
                since: nil,
                thumbnails: true,
                includeRAW: self.includeRAW,
                includeHEIF: true,
                includeMovies: self.includeMovies,
                includeUndated: true,
                last: self.lastCountLimit
            )
            _ = await self.runImporter(source: source, options: opts, folder: folderURL)
        }
    }

    #if canImport(Photos)
    func importFromPhotosLibrary(cameraModel: String? = nil) {
        guard !isImporting else { return }
        cancelActiveOperation()
        importRoute = .photos
        isImporting = true
        lastSummary = nil
        resultText = nil
        retryFailed = nil
        lastError = nil
        downloadProgress = 0

        activeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.importRoute = nil
                self.isImporting = false
                self.currentFileLabel = nil
            }
            let modelFilter = Self.normalizeModelFilter(cameraModel)
            let source = FujifilmPhotoLibrarySource(modelFilter: modelFilter) { [weak self] msg in
                Task { @MainActor [weak self] in self?.log(msg) }
            }
            let opts = ImportOptions(
                since: nil,
                thumbnails: true,
                includeRAW: self.includeRAW,
                includeHEIF: true,
                includeMovies: false,
                includeUndated: true,
                last: self.lastCountLimit
            )
            _ = await self.runImporter(source: source, options: opts)
        }
    }

    private static func normalizeModelFilter(_ cameraModel: String?) -> String? {
        guard let cameraModel else { return nil }
        let trimmed = cameraModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        #if os(iOS)
        let title = CameraAssetCatalog.modelTitle(forCameraNamed: trimmed)
        #else
        let title = trimmed.replacingOccurrences(
            of: #"^FUJIFILM\s+"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        #endif
        let compact = title
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: #"-[0-9A-Fa-f]{4,}$"#, with: "", options: .regularExpression)
            .uppercased()
        return compact.isEmpty ? nil : compact
    }
    #endif

    @discardableResult
    private func runImporter(
        source: any PhotoSource,
        options: ImportOptions,
        retryUnderlying: (any PhotoSource)? = nil,
        folder: URL? = nil
    ) async -> [ImportItem] {
        // Drain ordered callbacks before publishing the final summary.
        let (events, continuation) = AsyncStream<ImportEvent>.makeStream()
        let consumer = Task { () -> (failed: [ImportItem], extraSkips: Int) in
            var extraSkips = 0
            var downloading: String?
            var currentIndex = 0
            var currentTotal = 1
            var failed: [ImportItem] = []
            for await event in events {
                switch event {
                case .note(let message):
                    statusMessage = message
                    log("Import: \(message)")
                case .listed(let total):
                    statusMessage = String(localized: "Found \(total) candidate files…")
                    log("Import: listed \(total) candidate files")
                case .planned(let plan):
                    statusMessage = String(localized: "Importing \(plan.toFetch) new…")
                    log("Import plan: \(plan.toFetch) new · \(plan.already) already · \(plan.tooOld) older · \(plan.otherKinds) other")
                case .downloading(let item, let idx, let count):
                    downloading = item.id
                    currentIndex = idx
                    currentTotal = max(1, count)
                    currentFileLabel = "\(item.name) (\(idx)/\(count))"
                    downloadProgress = Double(idx - 1) / Double(currentTotal)
                case .progress(_, let bytes, let total):
                    if let total, total > 0 {
                        let frac = min(1.0, Double(bytes) / Double(total))
                        downloadProgress = (Double(max(0, currentIndex - 1)) + frac) / Double(currentTotal)
                    }
                case .saved(let item, let url, let bytes, _):
                    log("Saved \(item.name) (\(bytes / 1024) KB)")
                    #if os(iOS)
                    if autoSaveToPhotos, source.route != .photos, [.jpeg, .heif, .movie].contains(item.kind) {
                        do { try await saveToPhotosLibrary(url: url, kind: item.kind) }
                        catch { lastError = String(localized: "Saved in Koma only: \(CameraStudioService.describeError(error))") }
                    }
                    #endif
                case .failed(let item, let reason):
                    log("Failed \(item.name): \(reason)")
                    if downloading == item.id { failed.append(item) }
                case .skipped(let item, _):
                    // Files re-dated from their EXIF are skipped after planning.
                    if downloading == item.id { extraSkips += 1 }
                case .thumbnail: break
                }
            }
            return (failed, extraSkips)
        }
        defer { reloadLibrary() }
        do {
            let reconciliationErrors = await library.removeMissingFiles()
            for message in reconciliationErrors {
                log("Import library: \(message)")
            }
            try Task.checkCancellation()
            let summary = try await PhotoImporter.run(source: source, library: library, options: options) {
                continuation.yield($0)
            }
            continuation.finish()
            let (failed, extraSkips) = await consumer.value
            lastSummary = summary
            if !summary.interrupted { downloadProgress = 1 }
            if !failed.isEmpty, !Task.isCancelled {
                let targetSource = retryUnderlying ?? source
                retryFailed = { [weak self, failed] in
                    self?.importSubset(failed, from: targetSource, folder: folder, clearSelectionOnSuccess: false)
                }
            }
            finishBatch(saved: summary.saved.count, skipped: summary.plan.already + extraSkips,
                        failed: summary.failures.count, cancelled: summary.interrupted || Task.isCancelled)
            return failed
        } catch {
            continuation.finish()
            let (failed, _) = await consumer.value
            resultText = Task.isCancelled ? String(localized: "Cancelled") : nil
            statusMessage = resultText
            if !Task.isCancelled { lastError = CameraStudioService.describeError(error) }
            return failed
        }
    }

    // MARK: - Disconnect & Cleanup

    #if os(iOS)
    func disconnectWifi() {
        if wifi != nil || savedIdleTimerDisabled != nil { disconnectCamera() }
    }
    #endif

    /// Releases any active or connecting USB card-reader session and waits for its ImageCaptureCore close to finish.
    func disconnectUSBIfNeeded() async {
        guard activeUSBSource != nil || wifiPhase == .connectingUSB else { return }
        disconnectCamera()
        await closing?.value
    }

    func disconnectCamera() {
        // Forgetting a BLE camera must not cancel an independent local import.
        let localImport = importRoute == .folder || importRoute == .photos
        let operation = localImport ? nil : activeTask
        operation?.cancel()
        if !localImport { activeTask = nil }
        let thumbnailsInFlight = thumbnailTask
        clearThumbnailQueue()

        #if os(iOS)
        endWifiImportBackgroundTask()
        restoreScreenAwake()
        if let wifi {
            // A late join/rejoin must finish before leave, and leave must finish
            // before any later join, even for an immediate retry of the same SSID.
            closing = Task { [closing] in
                await closing?.value
                await operation?.value
                await thumbnailsInFlight?.value
                await wifi.close()
            }
        } else if let source = activeUSBSource {
            closing = Task { [closing] in
                await closing?.value
                await source.close()
            }
        }
        wifi = nil
        #else
        if let source = activeUSBSource {
            closing = Task { [closing] in
                await closing?.value
                await source.close()
            }
        }
        #endif
        activeUSBSource = nil
        listing = false
        retryFailed = nil
        pendingOpenGallery = false
        remoteItems = []
        thumbnails = [:]
        thumbnailImages = [:]
        selectedItemIDs = []
        cameraPrompt = nil
        #if os(iOS)
        wifiCredentials = nil
        #endif
        failedConnectionMethod = nil
        wifiPhase = .idle
        if !localImport { statusMessage = nil }
    }

    func cancelActiveOperation() {
        if wifiPhase.isBusy {
            disconnectCamera()
        } else {
            activeTask?.cancel()
        }
    }

    // MARK: - Local Library & Photos Export

    func reloadLibrary() {
        isLoadingLibrary = true
        let root = Self.libraryRoot
        libraryScan?.cancel()
        libraryScan = Task { [weak self] in
            let groups = await Task.detached(priority: .utility) { Self.scanLocalLibrary(at: root) }.value
            guard !Task.isCancelled else { return }
            self?.importedDays = groups
            self?.isLoadingLibrary = false
        }
    }

    #if canImport(Photos)
    func saveToPhotosLibrary(url: URL, kind: ImportFileKind) async throws {
        try await saveToPhotosLibrary(files: [(url, kind)])
    }

    func saveToPhotosLibrary(_ photos: [ImportedPhoto]) async throws {
        try await saveToPhotosLibrary(files: photos.filter(\.canSaveToPhotos).map { ($0.url, $0.kind) })
    }

    private func saveToPhotosLibrary(files: [(url: URL, kind: ImportFileKind)]) async throws {
        guard !files.isEmpty else { return }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            #if os(macOS)
            throw ImportError.notAuthorized("Allow Koma to save photos in System Settings › Privacy & Security › Photos.")
            #else
            throw ImportError.notAuthorized("Allow Koma to save photos in Settings › Privacy › Photos.")
            #endif
        }
        try await PHPhotoLibrary.shared().performChanges {
            for file in files {
                let asset = PHAssetCreationRequest.forAsset()
                asset.addResource(with: file.kind == .movie ? .video : .photo, fileURL: file.url, options: nil)
            }
        }
    }
    #endif

    func deleteImportedPhotos(_ photos: [ImportedPhoto]) async {
        let fileManager = FileManager.default
        var removedIDs: Set<String> = []
        for photo in photos {
            do {
                try fileManager.removeItem(at: photo.url)
                removedIDs.insert(photo.id)
                if let thumbnail = photo.thumbnailURL, thumbnail != photo.url {
                    try? fileManager.removeItem(at: thumbnail)
                }
            } catch {
                lastError = error.localizedDescription
            }
        }

        if photos.allSatisfy({ $0.route == "sample" }) {
            importedDays = importedDays.compactMap { group in
                let remaining = group.photos.filter { !removedIDs.contains($0.id) }
                return remaining.isEmpty ? nil : ImportedDayGroup(day: group.day, photos: remaining)
            }
        } else {
            let affectedDays = Set(photos.filter { removedIDs.contains($0.id) && $0.route != "sample" }.map(\.day))
            for day in affectedDays {
                do {
                    try await library.removeMissingFiles(from: day)
                } catch {
                    lastError = (error as? ImportError)?.description ?? error.localizedDescription
                }
            }
            reloadLibrary()
        }
    }

    // MARK: - Helpers

    #if os(iOS)
    var isWifiConnected: Bool { wifi != nil && wifiPhase.isConnected }

    var activeOrLastWifiCredentials: CameraWifiCredentials? {
        wifiCredentials ?? lastWifiCredentials
    }

    func clearLastWifiCredentials() {
        lastWifiCredentials = nil
    }
    #endif

    private var currentCameraSource: (any PhotoSource)? {
        #if os(iOS)
        if let camera = wifi?.camera, wifiPhase.isConnected { return camera }
        #endif
        if let activeUSBSource, wifiPhase.isConnected { return activeUSBSource }
        return nil
    }

    private func log(_ msg: String) {
        print("📸 \(msg)")
        onLog?(msg)
    }

    nonisolated static func readHeadEXIF(url: URL) -> ExifInfo? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 65_536) else { return nil }
        if let range = ExifReader.rafEmbeddedJPEG(head) {
            try? h.seek(toOffset: UInt64(range.lowerBound))
            guard let jpeg = try? h.read(upToCount: min(65_536, range.count)) else { return nil }
            return ExifReader.read(jpeg)
        }
        return ExifReader.read(head)
    }

    nonisolated private static func scanLocalLibrary(at root: URL) -> [ImportedDayGroup] {
        let fm = FileManager.default
        guard let dayDirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var groups: [ImportedDayGroup] = []
        for dir in dayDirs {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let day = dir.lastPathComponent
            if day == "Backups" || day == "Renders" { continue }

            let manifestURL = dir.appendingPathComponent("manifest.json")
            let manifest = (try? Data(contentsOf: manifestURL))
                .flatMap { try? JSONDecoder().decode(ImportManifest.self, from: $0) }
            let entryByFile = Dictionary(
                uniqueKeysWithValues: (manifest?.files ?? []).map { ($0.file, $0) }
            )

            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            var photos: [ImportedPhoto] = []
            for file in files {
                let name = file.lastPathComponent
                let kind = ImportFileKind(filename: name)
                guard kind != .other else { continue }
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let entry = entryByFile[name]
                let thumbCandidate = dir.appendingPathComponent(".thumbs/\(name).jpg")
                let thumbURL = fm.fileExists(atPath: thumbCandidate.path) ? thumbCandidate : nil
                let exif = (kind == .jpeg || kind == .raw) ? readHeadEXIF(url: file) : nil
                let look = exif.map(ShotLook.init) ?? .notRecorded

                photos.append(ImportedPhoto(
                    id: file.path,
                    url: file,
                    thumbnailURL: thumbURL,
                    fileName: name,
                    day: day,
                    kind: kind,
                    fileSize: size,
                    cameraModel: exif?.model ?? entry?.camera,
                    route: entry?.route,
                    exif: exif,
                    look: look,
                    metadata: kind == .movie ? PhotoMetadata() : PhotoMetadata(url: file)
                ))
            }

            if !photos.isEmpty {
                photos.sort { $0.fileName > $1.fileName }
                groups.append(ImportedDayGroup(day: day, photos: photos))
            }
        }
        groups.sort { $0.day > $1.day }
        return groups
    }
}

@MainActor
extension KomaNoticeCenter {
    func showTransferResult(
        for transfer: PhotoTransferService,
        retryTitle: String = String(localized: "Retry Failed"),
        duration: Duration = .seconds(2.8)
    ) {
        guard let message = transfer.resultText, !message.isEmpty else { return }
        if transfer.retryFailed != nil, let eventID = transfer.resultEventID {
            showWarning(
                message,
                action: KomaNoticeAction(title: retryTitle) { [weak transfer] in
                    guard let transfer, transfer.resultEventID == eventID else { return }
                    transfer.retryFailed?()
                },
                duration: .seconds(6.0)
            )
        } else {
            let isCancelled = message == String(localized: "Cancelled")
                || message.hasPrefix(String(localized: "Stopped"))
                || (transfer.lastSummary?.interrupted == true)
            if isCancelled {
                showInfo(message, duration: duration)
            } else {
                showSuccess(message, duration: duration)
            }
        }
    }
}

extension ImportLibrary {
    /// Check the files recorded by older app versions before FujiKit plans an import.
    /// These methods run on the same actor that adopts files and commits new downloads.
    func removeMissingFiles() -> [String] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: root.path) else { return [] }
        do {
            let folders = try fileManager.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
            )
            var errors: [String] = []
            for folder in folders where (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                do {
                    try removeMissingFiles(from: folder.lastPathComponent)
                } catch {
                    errors.append(String(describing: error))
                }
            }
            return errors
        } catch {
            return [error.localizedDescription]
        }
    }

    func removeMissingFiles(from day: String) throws {
        let fileManager = FileManager.default
        let url = manifestURL(for: day)
        guard fileManager.fileExists(atPath: url.path) else { return }

        var record = try manifest(for: day)
        let existingFiles = Set(try fileManager.contentsOfDirectory(atPath: folder(for: day).path))
        let count = record.files.count
        record.files.removeAll { !existingFiles.contains($0.file) }
        guard record.files.count != count else { return }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(record).write(to: url, options: .atomic)
    }
}

#if os(iOS)
extension PhotoTransferService {
    var hasSampleFrames: Bool {
        importedDays.contains { $0.photos.contains { $0.route == "sample" } }
    }

    func loadSampleFrames() {
        libraryScan?.cancel()
        libraryScan = nil
        isLoadingLibrary = false

        let specs: [(name: String, sim: FilmSimulation, shutter: Double, aperture: Double, iso: Int, colors: [UIColor])] = [
            ("DSCF1842.JPG", .classicChrome, 1.0 / 500.0, 2.0, 160, [
                UIColor(red: 0.16, green: 0.24, blue: 0.30, alpha: 1),
                UIColor(red: 0.38, green: 0.52, blue: 0.58, alpha: 1),
                UIColor(red: 0.85, green: 0.72, blue: 0.56, alpha: 1),
            ]),
            ("DSCF1841.JPG", .classicNeg, 1.0 / 250.0, 2.8, 320, [
                UIColor(red: 0.26, green: 0.13, blue: 0.12, alpha: 1),
                UIColor(red: 0.66, green: 0.29, blue: 0.22, alpha: 1),
                UIColor(red: 0.91, green: 0.67, blue: 0.38, alpha: 1),
            ]),
            ("DSCF1840.JPG", .acros, 1.0 / 1000.0, 4.0, 400, [
                UIColor(white: 0.10, alpha: 1),
                UIColor(white: 0.34, alpha: 1),
                UIColor(white: 0.78, alpha: 1),
            ]),
            ("DSCF1839.JPG", .realaAce, 1.0 / 125.0, 2.0, 200, [
                UIColor(red: 0.11, green: 0.24, blue: 0.19, alpha: 1),
                UIColor(red: 0.26, green: 0.52, blue: 0.40, alpha: 1),
                UIColor(red: 0.68, green: 0.84, blue: 0.73, alpha: 1),
            ]),
            ("DSCF1838.JPG", .nostalgicNeg, 1.0 / 640.0, 2.8, 160, [
                UIColor(red: 0.32, green: 0.22, blue: 0.13, alpha: 1),
                UIColor(red: 0.70, green: 0.46, blue: 0.22, alpha: 1),
                UIColor(red: 0.95, green: 0.82, blue: 0.58, alpha: 1),
            ]),
            ("DSCF1837.JPG", .velvia, 1.0 / 320.0, 2.0, 125, [
                UIColor(red: 0.14, green: 0.16, blue: 0.32, alpha: 1),
                UIColor(red: 0.54, green: 0.24, blue: 0.48, alpha: 1),
                UIColor(red: 0.92, green: 0.52, blue: 0.44, alpha: 1),
            ]),
        ]

        let sampleDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KomaSampleFrames", isDirectory: true)
        try? FileManager.default.createDirectory(at: sampleDir, withIntermediateDirectories: true)

        let dayFormatter = DateFormatter()
        dayFormatter.calendar = Calendar(identifier: .gregorian)
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"
        let todayKey = dayFormatter.string(from: Date())
        let yesterdayKey = dayFormatter.string(from: Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date())

        var todayPhotos: [ImportedPhoto] = []
        var yesterdayPhotos: [ImportedPhoto] = []
        for (index, spec) in specs.enumerated() {
            let fileURL = sampleDir.appendingPathComponent(spec.name)
            let data = Self.renderSampleJPEG(
                index: index, colors: spec.colors,
                shutter: spec.shutter,
                aperture: spec.aperture,
                iso: spec.iso
            )
            try? data.write(to: fileURL, options: .atomic)
            let exif = Self.readHeadEXIF(url: fileURL)
            let dayKey = index < 4 ? todayKey : yesterdayKey
            let photo = ImportedPhoto(
                id: fileURL.path,
                url: fileURL,
                thumbnailURL: fileURL,
                fileName: spec.name,
                day: dayKey,
                kind: .jpeg,
                fileSize: data.count,
                cameraModel: "X-E5",
                route: "sample",
                exif: exif,
                look: .filmSimulation(spec.sim),
                metadata: PhotoMetadata(url: fileURL)
            )
            if index < 4 {
                todayPhotos.append(photo)
            } else {
                yesterdayPhotos.append(photo)
            }
        }

        importedDays = [
            ImportedDayGroup(day: todayKey, photos: todayPhotos),
            ImportedDayGroup(day: yesterdayKey, photos: yesterdayPhotos),
        ]
    }

    func clearSampleFrames() {
        reloadLibrary()
    }

    private static func renderSampleJPEG(
        index: Int, colors: [UIColor],
        shutter: Double,
        aperture: Double,
        iso: Int
    ) -> Data {
        let size = CGSize(width: 800, height: 600)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let cg = ctx.cgContext
            let cgColors = colors.map(\.cgColor) as CFArray
            let space = CGColorSpaceCreateDeviceRGB()
            if let gradient = CGGradient(colorsSpace: space, colors: cgColors, locations: [0, 0.52, 1]) {
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: size.width, y: size.height),
                    options: []
                )
            }
            // Subtle sunlit horizon silhouette for realistic photographic depth
            cg.setFillColor(UIColor.black.withAlphaComponent(0.16).cgColor)
            cg.fill(CGRect(x: 0, y: size.height * 0.68, width: size.width, height: size.height * 0.32))
            cg.setFillColor(UIColor.white.withAlphaComponent(0.18).cgColor)
            cg.fillEllipse(in: CGRect(x: size.width * 0.62, y: size.height * 0.18, width: 120, height: 120))
        }

        let mutable = NSMutableData()
        guard let cgImage = image.cgImage,
              let dest = CGImageDestinationCreateWithData(mutable, UTType.jpeg.identifier as CFString, 1, nil) else {
            return image.jpegData(compressionQuality: 0.86) ?? Data()
        }
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.86,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "FUJIFILM",
                kCGImagePropertyTIFFModel: "X-E5",
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifExposureTime: shutter,
                kCGImagePropertyExifFNumber: aperture,
                kCGImagePropertyExifISOSpeedRatings: [iso],
                kCGImagePropertyExifDateTimeOriginal: String(format: "2026:12:21 %02d:42:10", 17 - index),
                kCGImagePropertyExifFocalLength: [23, 23, 35, 18, 56, 23][index],
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitudeRef: "E",
                kCGImagePropertyGPSLatitude: 31.20583 + Double(index / 2) * 0.004,
                kCGImagePropertyGPSLongitude: 121.44612 + Double(index / 2) * 0.006,
            ],
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        CGImageDestinationFinalize(dest)
        return mutable as Data
    }
}
#endif

/// Thin `PhotoSource` adapter so selective downloads and failed-item retries run
/// through FujiKit's `PhotoImporter.run` while keeping the active camera session open.
private final class SelectedItemsPhotoSource: PhotoSource, @unchecked Sendable {
    let route: ImportRoute
    private let underlying: any PhotoSource
    private let items: [ImportItem]
    private let cachedThumbnails: [String: Data]

    init(wrapping underlying: any PhotoSource, items: [ImportItem], cachedThumbnails: [String: Data] = [:]) {
        self.underlying = underlying
        self.route = underlying.route
        self.items = items
        self.cachedThumbnails = cachedThumbnails
    }

    func list(hint: ListHint) async throws -> [ImportItem] {
        items
    }

    func thumbnail(for item: ImportItem) async throws -> Data? {
        if let cached = cachedThumbnails[item.id], !cached.isEmpty {
            return cached
        }
        return try await underlying.thumbnail(for: item)
    }

    func read(_ item: ImportItem, offset: Int, length: Int) async throws -> Data? {
        try await underlying.read(item, offset: offset, length: length)
    }

    func download(_ item: ImportItem, to destination: URL, progress: @escaping @Sendable (Int, Int?) -> Void) async throws -> Int {
        try await underlying.download(item, to: destination, progress: progress)
    }

    func close() async {}
}

#if canImport(Photos)
/// Cross-platform Apple Photos source (iOS, iPadOS, macOS) that discovers both:
///  1. Every image asset in any user album named "Koma" (case-insensitive), even if renamed.
///  2. Fujifilm images across the Photos library (matching any Fujifilm body when `modelFilter` is nil).
nonisolated private final class FujifilmPhotoLibrarySource: PhotoSource, @unchecked Sendable {
    let route = ImportRoute.photos
    private let modelFilter: String?
    private let deepScan: Bool
    private let log: @Sendable (String) -> Void
    private let lock = NSLock()
    private var resources: [String: PHAssetResource] = [:]

    init(
        modelFilter: String? = nil,
        deepScan: Bool = false,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        let trimmed = modelFilter?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            self.modelFilter = Self.normalizeModel(trimmed)
        } else {
            self.modelFilter = nil
        }
        self.deepScan = deepScan
        self.log = log
    }

    private static func authorize() async -> Bool {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        return status == .authorized || status == .limited
    }

    private static func normalizeModel(_ raw: String) -> String {
        raw.replacingOccurrences(
            of: #"^FUJIFILM\s+"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        .replacingOccurrences(of: " ", with: "")
        .uppercased()
    }

    private static func startOfDay(_ day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static func assetResources(for asset: PHAsset) -> [PHAssetResource] {
        PHAssetResource.assetResources(for: asset).filter {
            [.photo, .alternatePhoto, .fullSizePhoto].contains($0.type)
        }
    }

    func list(hint: ListHint) async throws -> [ImportItem] {
        guard await Self.authorize() else {
            #if os(macOS)
            throw ImportError.notAuthorized("No access to the Photos library. Allow it in System Settings › Privacy & Security › Photos.")
            #else
            throw ImportError.notAuthorized("No access to the Photos library. Allow it in Settings › Privacy › Photos.")
            #endif
        }
        try Task.checkCancellation()

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        if let since = hint.since, let start = Self.startOfDay(since) {
            options.predicate = NSPredicate(format: "creationDate >= %@", start as NSDate)
        }

        // 1. Track all image assets inside any user album named "Koma" (case-insensitive).
        var komaAssetIDs: Set<String> = []
        var komaAssets: [PHAsset] = []
        let albums = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
        albums.enumerateObjects { collection, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let title = collection.localizedTitle,
                  title.compare("Koma", options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame else {
                return
            }
            let inAlbum = PHAsset.fetchAssets(in: collection, options: options)
            inAlbum.enumerateObjects { asset, _, assetStop in
                if Task.isCancelled { assetStop.pointee = true; return }
                guard asset.mediaType == .image else { return }
                if komaAssetIDs.insert(asset.localIdentifier).inserted {
                    komaAssets.append(asset)
                }
            }
        }
        try Task.checkCancellation()

        // 2. Enumerate the Photos library newest-first, deduplicating resources across library and Koma album.
        var candidates: [(asset: PHAsset, resource: PHAssetResource, inKomaAlbum: Bool)] = []
        var seenResourceIDs: Set<String> = []

        func appendResources(from asset: PHAsset, inKomaAlbum: Bool) {
            for r in Self.assetResources(for: asset) {
                guard deepScan || inKomaAlbum || PhotoLibrarySource.looksFujifilm(r.originalFilename) else {
                    continue
                }
                let id = "photos:\(asset.localIdentifier):\(r.type.rawValue)"
                if seenResourceIDs.insert(id).inserted {
                    candidates.append((asset, r, inKomaAlbum))
                }
            }
        }

        let libraryAssets = PHAsset.fetchAssets(with: .image, options: options)
        libraryAssets.enumerateObjects { asset, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            appendResources(from: asset, inKomaAlbum: komaAssetIDs.contains(asset.localIdentifier))
        }
        for asset in komaAssets {
            if Task.isCancelled { break }
            appendResources(from: asset, inKomaAlbum: true)
        }
        try Task.checkCancellation()

        log("Photos: \(libraryAssets.count) images, \(komaAssetIDs.count) in Koma album, \(candidates.count) candidates")

        let maxCount = hint.last.flatMap { $0 > 0 ? $0 : nil }
        var out: [ImportItem] = []

        for (asset, resource, inKomaAlbum) in candidates {
            try Task.checkCancellation()
            if let maxCount, out.count >= maxCount { break }

            let head = await Self.head(of: resource, bytes: 65_536)
            try Task.checkCancellation()

            let isRAF = resource.originalFilename.uppercased().hasSuffix(".RAF")
            let exif: ExifInfo? = {
                guard let head else { return nil }
                if let parsed = ExifReader.read(head) { return parsed }
                if isRAF, let range = ExifReader.rafEmbeddedJPEG(head), range.lowerBound < head.count {
                    return ExifReader.read(Data(head[range.lowerBound..<min(range.upperBound, head.count)]))
                }
                return nil
            }()

            let matchesModel: Bool = {
                guard let modelFilter else { return true }
                guard let model = exif?.model else { return false }
                return Self.normalizeModel(model) == modelFilter
            }()

            guard inKomaAlbum || isRAF || (exif?.isFujifilm == true && matchesModel) else {
                continue
            }

            let id = "photos:\(asset.localIdentifier):\(resource.type.rawValue)"
            lock.withLock { resources[id] = resource }
            let captured = exif?.captured ?? asset.creationDate.map { CaptureTime(date: $0) }
            out.append(
                ImportItem(
                    id: id,
                    name: resource.originalFilename,
                    size: nil,
                    captured: captured,
                    camera: exif?.model ?? modelFilter
                )
            )
        }

        let scopeLabel = modelFilter ?? "Fujifilm"
        log("Photos: \(out.count) matching \(scopeLabel) files")
        return out
    }

    func thumbnail(for item: ImportItem) async throws -> Data? {
        guard let r = resource(item), let head = await Self.head(of: r, bytes: 65_536) else { return nil }
        if let thumb = ExifReader.read(head)?.thumbnail { return thumb }
        if item.name.uppercased().hasSuffix(".RAF"),
           let range = ExifReader.rafEmbeddedJPEG(head),
           range.lowerBound < head.count {
            return ExifReader.read(Data(head[range.lowerBound..<min(range.upperBound, head.count)]))?.thumbnail
        }
        return nil
    }

    func read(_ item: ImportItem, offset: Int, length: Int) async throws -> Data? {
        guard offset == 0, let r = resource(item) else { return nil }
        return await Self.head(of: r, bytes: length)
    }

    func download(_ item: ImportItem, to destination: URL, progress: @escaping @Sendable (Int, Int?) -> Void) async throws -> Int {
        guard let r = resource(item) else {
            throw ImportError.invalid("\(item.name) isn't in this listing")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: r, toFile: destination, options: opts)
        let size = (try? fm.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.intValue ?? 0
        progress(size, size)
        return size
    }

    func close() async {}

    private func resource(_ item: ImportItem) -> PHAssetResource? {
        lock.withLock { resources[item.id] }
    }

    /// Streams only the first `bytes` of a resource (downloading from iCloud if needed), cancelling once reached.
    private static func head(of resource: PHAssetResource, bytes: Int) async -> Data? {
        let opts = PHAssetResourceRequestOptions()
        opts.isNetworkAccessAllowed = true
        let manager = PHAssetResourceManager.default()
        let acc = PhotoHeadAccumulator(limit: bytes)
        let cancellation = PhotoDataRequestCancellation()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
                let requestID = manager.requestData(
                    for: resource,
                    options: opts,
                    dataReceivedHandler: { chunk in
                        if acc.add(chunk) {
                            cancellation.cancel(manager: manager)
                            if let d = acc.finish() {
                                cont.resume(returning: d.isEmpty ? nil : d)
                            }
                        }
                    },
                    completionHandler: { _ in
                        if let d = acc.finish() {
                            cont.resume(returning: d.isEmpty ? nil : d)
                        }
                    }
                )
                cancellation.setRequestID(requestID, manager: manager)
            }
        } onCancel: {
            cancellation.cancel(manager: manager)
        }
    }
}

/// Collects streamed chunks up to `limit` and yields them at most once.
nonisolated private final class PhotoHeadAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var done = false
    private let limit: Int

    init(limit: Int) { self.limit = limit }

    func add(_ chunk: Data) -> Bool {
        lock.withLock {
            guard !done else { return false }
            data.append(chunk)
            return data.count >= limit
        }
    }

    func finish() -> Data? {
        lock.withLock {
            guard !done else { return nil }
            done = true
            return Data(data.prefix(limit))
        }
    }
}

/// Thread-safe handle for cancelling a `PHAssetResourceManager` data request even if cancelled before return.
nonisolated private final class PhotoDataRequestCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var requestID: PHAssetResourceDataRequestID?
    private var shouldCancel = false

    func setRequestID(_ id: PHAssetResourceDataRequestID, manager: PHAssetResourceManager) {
        guard id != PHInvalidAssetResourceDataRequestID else { return }
        let cancelNow = lock.withLock { () -> Bool in
            requestID = id
            return shouldCancel
        }
        if cancelNow {
            manager.cancelDataRequest(id)
        }
    }

    func cancel(manager: PHAssetResourceManager) {
        let id = lock.withLock { () -> PHAssetResourceDataRequestID? in
            shouldCancel = true
            return requestID
        }
        if let id {
            manager.cancelDataRequest(id)
        }
    }
}
#endif
