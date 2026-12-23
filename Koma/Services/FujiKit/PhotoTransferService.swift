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
#if os(iOS)
import Photos
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import UniformTypeIdentifiers

enum TransferRouteOption: String, CaseIterable, Identifiable {
    #if os(iOS)
    case wifi = "Wi-Fi"
    #endif
    case usb = "USB-C"
    case folder = "Folder"
    #if os(iOS)
    case photos = "Photos"
    #endif

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        #if os(iOS)
        case .wifi: return "wifi"
        #endif
        case .usb: return "cable.connector"
        case .folder: return "folder"
        #if os(iOS)
        case .photos: return "photo.on.rectangle"
        #endif
        }
    }

    var subtitle: String {
        switch self {
        #if os(iOS)
        case .wifi: return String(localized: "BLE wake + PTP/IP (JPEG & Video)")
        #endif
        case .usb: return String(localized: "USB-C Card Reader (RAW + JPEG)")
        case .folder: return String(localized: "SD Card Reader / Files Folder")
        #if os(iOS)
        case .photos: return String(localized: "Scan Fujifilm shots in Photos")
        #endif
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
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Koma", isDirectory: true)
    }

    let library = ImportLibrary(root: PhotoTransferService.libraryRoot)

    // MARK: Published state

    #if os(iOS)
    @Published var selectedRoute: TransferRouteOption = .wifi
    #else
    @Published var selectedRoute: TransferRouteOption = .usb
    #endif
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
    @Published private(set) var resultText: String?
    @Published private(set) var retryFailed: (() -> Void)?
    private var libraryScan: Task<Void, Never>?
    @Published private(set) var isLoadingLibrary = false

    var onLog: ((String) -> Void)?

    // Active transport handles
    #if os(iOS)
    private let network: CameraWifiSession.Network
    private var wifi: CameraWifiSession?
    #endif
    private var activeUSBSource: ImageCaptureFileSource?
    private var activeTask: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var thumbnailQueue: [ImportItem] = []
    private var queuedThumbIDs: Set<String> = []
    private var thumbnailTask: Task<Void, Never>?

    #if os(iOS)
    init(network: CameraWifiSession.Network = .init()) {
        self.network = network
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
        let session = CameraWifiSession(network: network)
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
                session.startKeepAlive()
            } catch {
                guard self.wifi === session else { return }
                self.connectionFailed(error)
            }
        }
    }
    #endif

    func connectUSB() {
        guard !isImporting else { return }
        disconnectCamera()
        lastError = nil
        wifiPhase = .connectingUSB
        statusMessage = String(localized: "Waiting for USB-C camera (USB CARD READER mode)…")
        let source = ImageCaptureFileSource()
        activeUSBSource = source
        activeTask = Task { [weak self, closing] in
            await closing?.value
            guard let self, !Task.isCancelled else { return }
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
                self.connectionFailed(error)
            }
        }
    }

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

    private func connectionFailed(_ error: Error) {
        disconnectCamera()
        guard !(error is CancellationError) else { return }
        let message = String(describing: error)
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
                if let data = try? await source.thumbnail(for: item), !data.isEmpty, !Task.isCancelled {
                    let image = await Task.detached(priority: .utility) { KomaImage(data: data) }.value
                    if !Task.isCancelled {
                        self.thumbnails[item.id] = data
                        if let image {
                            self.thumbnailImages[item.id] = image
                        }
                    }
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
            await self.finishInFlightThumbnail()
            defer {
                self.importRoute = nil
                self.isImporting = false
                self.currentFileLabel = nil
                self.pumpThumbnailQueueIfNeeded()
            }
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
            await self.finishInFlightThumbnail()
            let subset = SelectedItemsPhotoSource(wrapping: source, items: items, cachedThumbnails: self.thumbnails)
            let scoped = folder?.startAccessingSecurityScopedResource() == true
            defer {
                if scoped { folder?.stopAccessingSecurityScopedResource() }
                self.importRoute = nil
                self.isImporting = false
                self.currentFileLabel = nil
                self.pumpThumbnailQueueIfNeeded()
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

    #if os(iOS)
    func importFromPhotosLibrary(cameraModel: String) {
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
            let rawTitle = CameraAssetCatalog.modelTitle(forCameraNamed: cameraModel)
                .replacingOccurrences(of: " ", with: "")
            // Strip BLE trailing 4-hex suffix like "X-E5-1D7B" if reportedModel wasn't read yet.
            let modelToken = rawTitle.replacingOccurrences(
                of: #"-[0-9A-Fa-f]{4,}$"#,
                with: "",
                options: .regularExpression
            )
            let source = PhotoLibrarySource(model: modelToken.isEmpty ? "X100VI" : modelToken) { [weak self] msg in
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
                        catch { lastError = String(localized: "Saved in Koma only: \(error.localizedDescription)") }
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
            finishBatch(saved: summary.saved.count, skipped: summary.plan.already + extraSkips,
                        failed: summary.failures.count, cancelled: summary.interrupted || Task.isCancelled)
            if !failed.isEmpty, !Task.isCancelled {
                let targetSource = retryUnderlying ?? source
                retryFailed = { [weak self, failed] in
                    self?.importSubset(failed, from: targetSource, folder: folder, clearSelectionOnSuccess: false)
                }
            }
            return failed
        } catch {
            continuation.finish()
            let (failed, _) = await consumer.value
            resultText = Task.isCancelled ? String(localized: "Cancelled") : nil
            statusMessage = resultText
            if !Task.isCancelled { lastError = error.localizedDescription }
            return failed
        }
    }

    // MARK: - Disconnect & Cleanup

    #if os(iOS)
    func disconnectWifi() {
        if wifi != nil { disconnectCamera() }
    }
    #endif

    func disconnectCamera() {
        // Forgetting a BLE camera must not cancel an independent local import.
        let localImport = importRoute == .folder || importRoute == .photos
        let operation = localImport ? nil : activeTask
        operation?.cancel()
        if !localImport { activeTask = nil }
        let thumbnailsInFlight = thumbnailTask
        clearThumbnailQueue()

        #if os(iOS)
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
        remoteItems = []
        thumbnails = [:]
        thumbnailImages = [:]
        selectedItemIDs = []
        cameraPrompt = nil
        #if os(iOS)
        wifiCredentials = nil
        #endif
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

    #if os(iOS)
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
            throw ImportError.notAuthorized("Allow Koma to save photos in Settings › Privacy › Photos.")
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
