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
import Photos
import UIKit
import UniformTypeIdentifiers

enum TransferRouteOption: String, CaseIterable, Identifiable {
    case wifi = "Wi-Fi"
    case usb = "USB-C"
    case folder = "Folder"
    case photos = "Photos"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .wifi: return "wifi"
        case .usb: return "cable.connector"
        case .folder: return "folder"
        case .photos: return "photo.on.rectangle"
        }
    }

    var subtitle: String {
        switch self {
        case .wifi: return String(localized: "BLE wake + PTP/IP (JPEG & Video)")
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
    case connected(cameraName: String, count: Int, battery: UInt32?)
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

    @Published var selectedRoute: TransferRouteOption = .wifi
    @Published var wifiPhase: WifiConnectionPhase = .idle
    @Published var cameraPrompt: String?
    @Published var wifiCredentials: CameraWifiCredentials?
    @Published var photoSize: PhotoSize = .original
    @Published var includeMovies = false
    @Published var includeRAW = true
    @Published var lastCountLimit: Int? = 30
    @Published var autoSaveToPhotos: Bool = PairedCameraStore.autoSaveToPhotos {
        didSet { PairedCameraStore.autoSaveToPhotos = autoSaveToPhotos }
    }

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
    @Published var selectedItemIDs: Set<String> = []
    @Published private(set) var isImporting = false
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
    @Published private(set) var resultText: String?
    @Published private(set) var retryFailed: (() -> Void)?
    private var libraryScan: Task<Void, Never>?
    private var batchID = UUID()
    @Published private(set) var isLoadingLibrary = false

    var onLog: ((String) -> Void)?

    // Active transport handles
    private var activeWifiCamera: FujiWifiCamera?
    private var activeUSBSource: ImageCaptureFileSource?
    private var activeJoinedSSID: String?
    private var activeTask: Task<Void, Never>?
    private var keepAliveTask: Task<Void, Never>?
    private var loadingThumbIDs: Set<String> = []

    init() {
        reloadLibrary()
    }

    // MARK: - Wi-Fi Gallery Connect (BLE Wake via shared Koma GATTClient → NEHotspotConfiguration → PTP/IP)

    func connectWifi(
        using gatt: any GATTClient,
        skipBLEWake: Bool = false,
        manualSSID: String? = nil,
        manualPassword: String = ""
    ) {
        guard !isImporting else { return }
        if activeWifiCamera != nil || activeUSBSource != nil { disconnectCamera() }
        cancelActiveOperation()
        lastError = nil
        cameraPrompt = nil

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let creds: CameraWifiCredentials?
                if skipBLEWake {
                    if let ssid = manualSSID?.trimmingCharacters(in: .whitespacesAndNewlines), !ssid.isEmpty {
                        creds = CameraWifiCredentials(ssid: ssid, password: manualPassword)
                    } else {
                        creds = nil
                    }
                } else {
                    self.wifiPhase = .wakingBLE
                    self.statusMessage = String(localized: "Waking camera Wi-Fi over Bluetooth…")
                    self.log("Waking camera Wi-Fi over Koma BLE link…")

                    let wakeCreds = try await FujiWifiWake.run(gatt, function: FujiWifiWake.inCameraViewing) { msg in
                        Task { @MainActor [weak self] in self?.log("BLE wake: \(msg)") }
                    }
                    self.wifiCredentials = wakeCreds
                    creds = wakeCreds
                }

                try Task.checkCancellation()

                if let creds {
                    self.wifiPhase = .joiningWifi(creds.ssid)
                    self.statusMessage = String(localized: "Joining \(creds.ssid)…")
                    self.log("Joining camera Wi-Fi \(creds.description)…")
                    try await HotspotWifiJoiner.join(creds) { msg in
                        Task { @MainActor [weak self] in self?.log("Wi-Fi join: \(msg)") }
                    }
                    self.activeJoinedSSID = creds.ssid
                }

                try Task.checkCancellation()

                self.wifiPhase = .connectingPTP
                self.statusMessage = String(localized: "Connecting to camera gallery…")
                let clientName = PairedCameraStore.identityName
                var cfg = FujiWifiCamera.Config()
                cfg.transport.clientName = clientName
                cfg.photoSize = self.photoSize

                let rejoinCreds = creds
                let camera = FujiWifiCamera(
                    config: cfg,
                    log: { [weak self] msg in
                        Task { @MainActor [weak self] in self?.log("Wi-Fi: \(msg)") }
                    },
                    prompt: { [weak self] promptText in
                        Task { @MainActor [weak self] in
                            self?.cameraPrompt = promptText
                            self?.statusMessage = promptText
                            self?.log("Camera prompt: \(promptText)")
                        }
                    },
                    rejoin: rejoinCreds.map { c in
                        { @Sendable in
                            do {
                                try await HotspotWifiJoiner.join(c)
                                return true
                            } catch {
                                return false
                            }
                        }
                    }
                )
                self.activeWifiCamera = camera

                let gallery = try await camera.connect()
                self.cameraPrompt = nil
                self.statusMessage = String(localized: "Listing photos…")

                let hint = ListHint(since: nil, last: self.lastCountLimit)
                let listed = try await camera.list(hint: hint)
                let filtered = listed.filter { item in
                    switch item.kind {
                    case .jpeg, .heif: return true
                    case .movie: return self.includeMovies
                    case .raw: return false
                    case .other: return false
                    }
                }.sorted { a, b in
                    switch (a.captured, b.captured) {
                    case let (x?, y?) where x != y: return x > y
                    default: return a.name > b.name
                    }
                }

                self.remoteItems = filtered
                self.thumbnails = [:]
                self.selectedItemIDs = []
                let camName = gallery.cameraName ?? "FUJIFILM"
                self.wifiPhase = .connected(cameraName: camName, count: filtered.count, battery: gallery.battery)
                self.statusMessage = String(localized: "\(filtered.count) items ready on \(camName)")
                self.log("Wi-Fi gallery connected: \(camName), \(filtered.count) items")
                self.startWifiKeepAlive()
            } catch is CancellationError {
                self.wifiPhase = .idle
                self.statusMessage = String(localized: "Cancelled")
            } catch {
                self.wifiPhase = .failed(error.localizedDescription)
                self.lastError = "\(error)"
                self.statusMessage = nil
                self.log("Wi-Fi connect failed: \(error)")
            }
        }
    }

    // MARK: - USB-C Card Reader Connect (iPhone/iPad USB-C via ImageCaptureCore)

    func connectUSB() {
        guard !isImporting else { return }
        if activeWifiCamera != nil || activeUSBSource != nil { disconnectCamera() }
        cancelActiveOperation()
        lastError = nil
        cameraPrompt = nil

        activeTask = Task { [weak self] in
            guard let self else { return }
            self.wifiPhase = .connectingUSB
            self.statusMessage = String(localized: "Waiting for USB-C camera (USB CARD READER mode)…")
            self.log("Opening USB-C ImageCaptureCore card source…")

            let source = ImageCaptureFileSource()
            source.trace = { [weak self] msg in
                Task { @MainActor [weak self] in self?.log("USB: \(msg)") }
            }
            self.activeUSBSource = source

            do {
                try await source.connect()
                let listed = try await source.list(hint: ListHint(since: nil, last: self.lastCountLimit))
                let filtered = listed.filter { item in
                    switch item.kind {
                    case .jpeg, .heif: return true
                    case .raw: return self.includeRAW
                    case .movie: return self.includeMovies
                    case .other: return false
                    }
                }.sorted { a, b in
                    switch (a.captured, b.captured) {
                    case let (x?, y?) where x != y: return x > y
                    default: return a.name > b.name
                    }
                }

                let limited = self.lastCountLimit.map { Array(filtered.prefix($0)) } ?? filtered
                self.remoteItems = limited
                self.thumbnails = [:]
                self.selectedItemIDs = []
                let name = source.cameraName ?? "FUJIFILM USB"
                self.wifiPhase = .connected(cameraName: name, count: limited.count, battery: nil)
                self.statusMessage = String(localized: "\(limited.count) files ready on \(name)")
                self.log("USB-C card listed: \(name), \(limited.count) items")
            } catch is CancellationError {
                self.wifiPhase = .idle
                self.statusMessage = String(localized: "Cancelled")
            } catch {
                self.wifiPhase = .failed("\(error)")
                self.lastError = "\(error)"
                self.log("USB-C connect failed: \(error)")
            }
        }
    }

    // MARK: - Thumbnails & Selective Download

    func loadThumbnailIfNeeded(for item: ImportItem) {
        guard thumbnails[item.id] == nil, !loadingThumbIDs.contains(item.id) else { return }
        guard let source = currentCameraSource else { return }
        loadingThumbIDs.insert(item.id)

        Task { [weak self] in
            defer { Task { @MainActor [weak self] in self?.loadingThumbIDs.remove(item.id) } }
            if let data = try? await source.thumbnail(for: item), !data.isEmpty {
                await MainActor.run {
                    self?.thumbnails[item.id] = data
                }
            }
        }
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

    func updatePhotoSize(_ size: PhotoSize) {
        photoSize = size
        Task { [weak self] in
            await self?.activeWifiCamera?.setPhotoSize(size)
        }
    }

    func downloadSelected() {
        let targets = remoteItems.filter { selectedItemIDs.contains($0.id) }
        downloadItems(targets)
    }

    // Quick actions search the whole card, independent of the gallery preview limit.
    func importNew(todayOnly: Bool) {
        guard let source = currentCameraSource, !isImporting else { return }
        let today = ImportDay.today()
        downloadProgress = 0
        isImporting = true
        lastSummary = nil
        resultText = nil
        retryFailed = nil
        lastError = nil
        statusMessage = String(localized: "Checking camera…")
        activeTask = Task {
            do {
                let files = try await source.list(hint: ListHint(since: todayOnly ? today : nil, last: nil))
                try Task.checkCancellation()
                let targets = files.filter { item in
                    if todayOnly && item.dayKey != today { return false }
                    switch item.kind {
                    case .jpeg, .heif: return true
                    case .movie: return includeMovies
                    case .raw: return activeUSBSource != nil && includeRAW
                    case .other: return false
                    }
                }
                isImporting = false
                if targets.isEmpty {
                    resultText = String(localized: "No matching files")
                    statusMessage = resultText
                } else {
                    downloadItems(targets)
                }
            } catch {
                isImporting = false
                resultText = Task.isCancelled ? String(localized: "Cancelled") : nil
                statusMessage = resultText
                if !Task.isCancelled { lastError = error.localizedDescription }
            }
        }
    }

    private func finishBatch(saved: Int, skipped: Int, failed: Int, cancelled: Bool) {
        let counts = String(localized: "\(saved) imported · \(skipped) skipped · \(failed) failed")
        resultText = cancelled ? String(localized: "Stopped · \(counts)") : counts
        statusMessage = resultText
    }

    private func downloadItems(_ items: [ImportItem], retrySource: (any PhotoSource)? = nil, folder: URL? = nil) {
        guard !items.isEmpty, let source = retrySource ?? currentCameraSource else { return }
        guard !isImporting else { return }

        isImporting = true
        lastSummary = nil
        resultText = nil
        retryFailed = nil
        batchID = UUID()
        lastError = nil
        downloadProgress = 0
        currentFileLabel = nil

        activeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isImporting = false
                self.currentFileLabel = nil
            }
            let scoped = folder?.startAccessingSecurityScopedResource() == true
            defer { if scoped { folder?.stopAccessingSecurityScopedResource() } }
            var savedCount = 0
            var skipped = 0
            var failed: [ImportItem] = []
            let run = self.batchID
            let totalCount = items.count

            for (idx, item) in items.enumerated() {
                if Task.isCancelled { break }
                self.currentFileLabel = "\(item.name) (\(idx + 1)/\(totalCount))"
                self.statusMessage = String(localized: "Downloading \(item.name) (\(idx + 1)/\(totalCount))…")

                do {
                    let day = item.dayKey
                    try await self.library.removeMissingFiles(from: day)
                    let status = try await self.library.status(of: item, day: day, route: source.route)
                    var fileName: String
                    switch status {
                    case .new(let name):
                        fileName = name
                    case .already, .adopted:
                        skipped += 1
                        self.log("Skipped \(item.name) (already in library)")
                        self.downloadProgress = Double(idx + 1) / Double(totalCount)
                        continue
                    }

                    let staged = try await self.library.stagingURL(for: item)
                    let bytes = try await source.download(item, to: staged) { [weak self] got, total in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            guard self.batchID == run, self.isImporting else { return }
                            let fileFrac = total.map { $0 > 0 ? min(1.0, Double(got) / Double($0)) : 0 } ?? 0
                            self.downloadProgress = (Double(idx) + fileFrac) / Double(totalCount)
                        }
                    }

                    try Task.checkCancellation()
                    // Retried files must pass the same completeness checks as first imports.
                    if item.kind == .jpeg ? !JPEGCheck.isComplete(staged) : bytes < (item.size ?? 0) {
                        try? FileManager.default.removeItem(at: staged)
                        throw ImportError.incomplete(item.name)
                    }
                    let exif = Self.readHeadEXIF(url: staged)
                    let captured = exif?.captured ?? item.captured
                    let finalDay = captured?.dayKey ?? day
                    try Task.checkCancellation()
                    if finalDay != day {
                        try await self.library.removeMissingFiles(from: finalDay)
                        switch try await self.library.status(of: item, day: finalDay, route: source.route) {
                        case .new(let name): fileName = name
                        case .already, .adopted:
                            try? FileManager.default.removeItem(at: staged)
                            skipped += 1
                            self.downloadProgress = Double(idx + 1) / Double(totalCount)
                            continue
                        }
                    }
                    var stamped = item
                    stamped.camera = exif?.model ?? item.camera

                    let (finalURL, _) = try await self.library.commit(
                        staged: staged,
                        item: stamped,
                        fileName: fileName,
                        day: finalDay,
                        captured: captured,
                        route: source.route,
                        camera: stamped.camera
                    )
                    if let thumb = self.thumbnails[item.id] {
                        _ = try? await self.library.saveThumbnail(thumb, for: item, day: finalDay)
                    }

                    savedCount += 1
                    let lookLabel = exif.map { ShotLook($0).label } ?? "—"
                    self.log("Saved \(item.name) (\(bytes / 1024) KB · \(lookLabel))")

                    if source.route != .photos && self.autoSaveToPhotos && (item.kind == .jpeg || item.kind == .heif || item.kind == .movie) {
                        do { try await self.saveToPhotosLibrary(url: finalURL, kind: item.kind) }
                        catch { self.lastError = String(localized: "Saved in Koma only: \(error.localizedDescription)") }
                    }

                    self.downloadProgress = Double(idx + 1) / Double(totalCount)
                } catch is CancellationError {
                    break
                } catch {
                    if Task.isCancelled { break }
                    failed.append(item)
                    self.lastError = "\(item.name): \(error)"
                    self.log("Failed \(item.name): \(error)")
                }
            }

            self.finishBatch(saved: savedCount, skipped: skipped, failed: failed.count,
                             cancelled: Task.isCancelled || savedCount + skipped + failed.count < totalCount)
            if retrySource != nil || self.currentCameraSource === source {
                let remaining = items.dropFirst(savedCount + skipped + failed.count)
                self.selectedItemIDs = Set((failed + remaining).map(\.id)).intersection(self.remoteItems.map(\.id))
                if !failed.isEmpty {
                    self.retryFailed = { [weak self, failed] in self?.downloadItems(failed, retrySource: retrySource, folder: folder) }
                }
            }
            self.reloadLibrary()
        }
    }

    // MARK: - Folder (SD Card / Files) & Apple Photos Batch Import

    func importFromFolder(_ folderURL: URL) {
        guard !isImporting else { return }
        cancelActiveOperation()
        isImporting = true
        lastSummary = nil
        resultText = nil
        retryFailed = nil
        batchID = UUID()
        lastError = nil
        downloadProgress = 0

        activeTask = Task { [weak self] in
            guard let self else { return }
            let accessed = folderURL.startAccessingSecurityScopedResource()
            defer {
                if accessed { folderURL.stopAccessingSecurityScopedResource() }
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
            await self.runImporter(source: source, options: opts, folder: folderURL)
        }
    }

    func importFromPhotosLibrary(cameraModel: String) {
        guard !isImporting else { return }
        cancelActiveOperation()
        isImporting = true
        lastSummary = nil
        resultText = nil
        retryFailed = nil
        batchID = UUID()
        lastError = nil
        downloadProgress = 0

        activeTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isImporting = false
                self.currentFileLabel = nil
            }
            let modelToken = CameraAssetCatalog.modelTitle(forCameraNamed: cameraModel)
                .replacingOccurrences(of: " ", with: "")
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
            await self.runImporter(source: source, options: opts)
        }
    }

    private func runImporter(source: any PhotoSource, options: ImportOptions, folder: URL? = nil) async {
        // Drain ordered callbacks before publishing the final summary.
        let (events, continuation) = AsyncStream<ImportEvent>.makeStream()
        let consumer = Task { () -> (failed: [ImportItem], extraSkips: Int) in
            var extraSkips = 0
            var downloading: String?
            var failed: [ImportItem] = []
            for await event in events {
                switch event {
                case .note(let message): statusMessage = message
                case .listed(let total): statusMessage = String(localized: "Found \(total) candidate files…")
                case .planned(let plan): statusMessage = String(localized: "Importing \(plan.toFetch) new…")
                case .downloading(let item, let idx, let count):
                    downloading = item.id
                    currentFileLabel = "\(item.name) (\(idx)/\(count))"
                    downloadProgress = Double(idx - 1) / Double(max(1, count))
                case .saved(let item, let url, _, _):
                    if autoSaveToPhotos, source.route != .photos, [.jpeg, .heif, .movie].contains(item.kind) {
                        do { try await saveToPhotosLibrary(url: url, kind: item.kind) }
                        catch { lastError = String(localized: "Saved in Koma only: \(error.localizedDescription)") }
                    }
                case .failed(let item, let reason):
                    log("Failed \(item.name): \(reason)")
                    if downloading == item.id { failed.append(item) }
                case .skipped(let item, _):
                    // Files re-dated from their EXIF are skipped after planning.
                    if downloading == item.id { extraSkips += 1 }
                case .thumbnail, .progress: break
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
            if !failed.isEmpty {
                retryFailed = { [weak self] in self?.downloadItems(failed, retrySource: source, folder: folder) }
            }
        } catch {
            continuation.finish()
            _ = await consumer.value
            resultText = Task.isCancelled ? String(localized: "Cancelled") : nil
            statusMessage = resultText
            if !Task.isCancelled { lastError = error.localizedDescription }
        }
    }

    // MARK: - Disconnect & Cleanup

    func disconnectCamera() {
        cancelActiveOperation()
        keepAliveTask?.cancel()
        keepAliveTask = nil

        let wifiCam = activeWifiCamera
        let usbSrc = activeUSBSource
        let ssid = activeJoinedSSID
        activeWifiCamera = nil
        activeUSBSource = nil
        activeJoinedSSID = nil

        retryFailed = nil
        remoteItems = []
        thumbnails = [:]
        selectedItemIDs = []
        cameraPrompt = nil
        wifiPhase = .idle
        statusMessage = nil

        Task {
            await wifiCam?.close()
            await usbSrc?.close()
            if let ssid {
                HotspotWifiJoiner.leave(ssid)
            }
        }
    }

    func cancelActiveOperation() {
        activeTask?.cancel()
        activeTask = nil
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

    private var currentCameraSource: (any PhotoSource)? {
        if let activeWifiCamera { return activeWifiCamera }
        if let activeUSBSource { return activeUSBSource }
        return nil
    }

    private func startWifiKeepAlive() {
        keepAliveTask?.cancel()
        keepAliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, let cam = self?.activeWifiCamera else { return }
                _ = await cam.keepAlive(idle: .seconds(3))
            }
        }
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

extension PhotoTransferService {
    var hasSampleFrames: Bool {
        importedDays.contains { $0.day == "2026-12-21" && $0.photos.contains { $0.route == "sample" } }
    }

    func loadSampleFrames() {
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

        var photos: [ImportedPhoto] = []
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
            photos.append(ImportedPhoto(
                id: fileURL.path,
                url: fileURL,
                thumbnailURL: fileURL,
                fileName: spec.name,
                day: "2026-12-21",
                kind: .jpeg,
                fileSize: data.count,
                cameraModel: "X-E5",
                route: "sample",
                exif: exif,
                look: .filmSimulation(spec.sim),
                metadata: PhotoMetadata(url: fileURL)
            ))
        }

        importedDays = [ImportedDayGroup(day: "2026-12-21", photos: photos)]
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
