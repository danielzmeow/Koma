//
//  CameraStudioService.swift
//  Koma
//
//  Hosts the full FujiKit creative & camera-management suite on iOS:
//   1. Film Simulation Analytics (`LookCounts` on Koma library or any SD card folder)
//   2. Custom Recipes C1–C7 & Live Look (`CameraLink.usb()` / `MockCameraLink`, `SlotBackup`, `SlotFields`, `LiveControl`)
//   3. In-Camera RAW Conversion over USB-C (`FujiRawConverter`, `D185Profile`, `RenderSettings`)
//   4. BLE Camera Settings Backup & `.dat` Inspector (`FujiBLEFlows.backupSettings` over Koma's shared BLE link + `FujiSettingsFile`)
//

import Combine
import Foundation
import FujiKit
import Photos

struct SavedSettingsBackup: Identifiable, Equatable {
    let url: URL
    let name: String
    let date: Date
    let size: Int
    let probe: FujiSettingsFile.Probe

    var id: String { url.path }
}

struct RenderedRawOutput: Identifiable {
    let id = UUID()
    let recipeName: String
    let imageData: Data
    let fileURL: URL
    let steps: [FujiRawConverter.Step]
    let totalMs: Double
}

@MainActor
final class CameraStudioService: ObservableObject {
    // MARK: Directories

    static var backupsDir: URL {
        PhotoTransferService.libraryRoot.appendingPathComponent("Backups", isDirectory: true)
    }

    static var rendersDir: URL {
        PhotoTransferService.libraryRoot.appendingPathComponent("Renders", isDirectory: true)
    }

    static var recipesFileURL: URL {
        PhotoTransferService.libraryRoot.appendingPathComponent("recipes.json")
    }

    // MARK: 1. Film Simulation Analytics (LookCounts)

    @Published private(set) var lookCounts: LookCounts?
    @Published private(set) var isScanningLooks = false
    @Published private(set) var lookError: String?

    // MARK: 2. Recipe Library & USB-C C1–C7 Slots + Live Look

    @Published var recipes: [Recipe] = []
    @Published private(set) var usbLinkState: CameraLinkState = .searching
    @Published private(set) var isUSBConnected = false
    @Published private(set) var isUsingMockUSB = false
    @Published private(set) var cameraSlots: [SlotSnapshot] = []
    @Published private(set) var lastSlotReports: [SlotReport] = []
    @Published private(set) var lastLiveSnapshot: LiveSnapshot?
    @Published private(set) var lastSlotBackupURL: URL?
    @Published private(set) var isWorkingOnSlots = false
    @Published private(set) var slotStatusMessage: String?
    @Published private(set) var slotError: String?

    // MARK: 3. USB-C In-Camera RAW Conversion (FujiRawConverter)

    @Published private(set) var rawConvCameraInfo: FujiRawConverter.CameraInfo?
    @Published private(set) var loadedRAFName: String?
    @Published private(set) var loadedRAFResult: FujiRawConverter.LoadResult?
    @Published private(set) var renderedOutputs: [RenderedRawOutput] = []
    @Published private(set) var isRawConvBusy = false
    @Published private(set) var rawConvStatus: String?
    @Published private(set) var rawConvError: String?

    // MARK: 4. BLE Settings Backup & .dat Inspector

    @Published private(set) var isBackingUpBLE = false
    @Published private(set) var bleBackupBytes = 0
    @Published private(set) var bleBackupStatus: String?
    @Published private(set) var bleBackupError: String?
    @Published private(set) var savedBackups: [SavedSettingsBackup] = []
    @Published private(set) var inspectedProbe: FujiSettingsFile.Probe?
    @Published private(set) var inspectedFile: FujiSettingsFile?
    @Published private(set) var inspectedFileName: String?

    var onLog: ((String) -> Void)?

    private var activeCameraLink: (any CameraLinking)?
    private var usbStateTask: Task<Void, Never>?
    private var rawConverter: FujiRawConverter?

    init() {
        loadRecipes()
        reloadSavedBackups()
    }

    // MARK: - 1. Film Simulation Analytics (LookCounts)

    func analyzeKomaLibrary() {
        analyzeFolder(PhotoTransferService.libraryRoot, securityScoped: false)
    }

    func analyzeFolder(_ url: URL, securityScoped: Bool = true) {
        isScanningLooks = true
        lookError = nil
        let path = url.path
        Task.detached(priority: .userInitiated) {
            let accessed = securityScoped ? url.startAccessingSecurityScopedResource() : false
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                let counts = try LookCounts.scan(folder: path)
                await MainActor.run { [weak self] in
                    self?.lookCounts = counts
                    self?.isScanningLooks = false
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.lookError = "\(error)"
                    self?.isScanningLooks = false
                }
            }
        }
    }

    // MARK: - 2. Recipe Library & USB-C C1–C7 + Live Look

    func addRecipe(_ recipe: Recipe) {
        recipes.insert(recipe, at: 0)
        persistRecipes()
    }

    func deleteRecipes(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where recipes.indices.contains(index) {
            recipes.remove(at: index)
        }
        persistRecipes()
    }

    func importRecipes(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            if let list = try? JSONDecoder().decode([Recipe].self, from: data) {
                recipes.insert(contentsOf: list, at: 0)
            } else {
                let single = try Recipe.single(from: data, pathLabel: url.lastPathComponent)
                recipes.insert(single, at: 0)
            }
            persistRecipes()
            slotStatusMessage = "Imported recipes from \(url.lastPathComponent)"
        } catch {
            slotError = "Import failed: \(error)"
        }
    }

    func connectUSBRecipes(useMock: Bool = false) {
        slotError = nil
        isWorkingOnSlots = true
        isUsingMockUSB = useMock
        slotStatusMessage = useMock
            ? "Connecting to Mock X100VI…"
            : "Connecting over USB-C (set camera to USB RAW CONV./BACKUP RESTORE)…"

        Task { [weak self] in
            guard let self else { return }
            defer { self.isWorkingOnSlots = false }
            await self.disconnectUSBRecipes()

            let link: any CameraLinking = useMock
                ? MockCameraLink(scenario: .success, model: "X100VI")
                : CameraLink.usb(searchTimeout: .seconds(30)) { msg in
                    Task { @MainActor [weak self] in self?.log("USB Recipe: \(msg)") }
                }
            self.activeCameraLink = link

            self.usbStateTask = Task { [weak self] in
                for await state in link.state {
                    await MainActor.run {
                        self?.usbLinkState = state
                    }
                }
            }

            do {
                try await link.connect()
                self.isUSBConnected = true
                if let realLink = link as? CameraLink {
                    let snapshots = try await realLink.fujiCamera.readAll()
                    self.cameraSlots = snapshots
                    self.slotStatusMessage = "Connected · Read \(snapshots.count) slots"
                } else {
                    self.cameraSlots = Self.demoSnapshots(from: self.recipes)
                    self.slotStatusMessage = "Connected to Mock X100VI"
                }
                self.log("USB recipe link ready (\(useMock ? "mock" : "hardware"))")
            } catch {
                self.isUSBConnected = false
                self.slotError = "\(error)"
                self.slotStatusMessage = nil
                self.log("USB recipe connect failed: \(error)")
            }
        }
    }

    func disconnectUSBRecipes() async {
        usbStateTask?.cancel()
        usbStateTask = nil
        if let link = activeCameraLink {
            await link.disconnect()
        }
        activeCameraLink = nil
        isUSBConnected = false
        usbLinkState = .searching
    }

    func writeRecipe(_ recipe: Recipe, toSlot slot: Int) {
        guard let link = activeCameraLink else {
            slotError = "Connect a camera over USB-C (or Mock mode) first."
            return
        }
        isWorkingOnSlots = true
        slotError = nil
        slotStatusMessage = "Backing up and writing \"\(recipe.name)\" to C\(slot)…"

        Task { [weak self] in
            guard let self else { return }
            defer { self.isWorkingOnSlots = false }
            do {
                let placement = FujiSettingsFile.LookPlacement(slot: slot, recipe: recipe)
                let backupDir = Self.backupsDir
                let report = try await link.load(
                    placements: [placement],
                    protectedSlots: [],
                    onBackup: { backup in
                        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
                        let url = backupDir.appendingPathComponent("slots-\(SlotBackup.fileStamp()).json")
                        try backup.jsonData().write(to: url, options: .atomic)
                        Task { @MainActor [weak self] in self?.lastSlotBackupURL = url }
                    },
                    onSlot: { slotReport in
                        Task { @MainActor [weak self] in
                            self?.lastSlotReports.insert(slotReport, at: 0)
                        }
                    }
                )
                if let realLink = link as? CameraLink, let refreshed = try? await realLink.fujiCamera.readAll() {
                    self.cameraSlots = refreshed
                }
                self.slotStatusMessage = report.isClean
                    ? "C\(slot) updated & read-back verified."
                    : "C\(slot) written with notes — check report below."
                self.log("Wrote \(recipe.name) to C\(slot) (clean: \(report.isClean))")
            } catch {
                self.slotError = "\(error)"
                self.slotStatusMessage = nil
                self.log("Slot write failed: \(error)")
            }
        }
    }

    func applyLiveLook(_ recipe: Recipe) {
        guard let link = activeCameraLink else {
            slotError = "Connect a camera over USB-C first."
            return
        }
        isWorkingOnSlots = true
        slotError = nil
        slotStatusMessage = "Applying \"\(recipe.name)\" to live C0 shooting state…"

        Task { [weak self] in
            guard let self else { return }
            defer { self.isWorkingOnSlots = false }
            do {
                let report = try await link.applyLookLive(recipe, only: nil) { snapshot in
                    Task { @MainActor [weak self] in
                        self?.lastLiveSnapshot = snapshot
                    }
                }
                self.slotStatusMessage = "Live look applied (\(report.write.written.count)/\(report.write.attempted) props)."
                self.log("Applied live look \(recipe.name): \(report.write.line)")
            } catch {
                self.slotError = "\(error)"
                self.slotStatusMessage = nil
            }
        }
    }

    func undoLiveLook() {
        guard let link = activeCameraLink, let snapshot = lastLiveSnapshot else { return }
        isWorkingOnSlots = true
        slotError = nil
        slotStatusMessage = "Restoring previous live C0 state…"

        Task { [weak self] in
            guard let self else { return }
            defer { self.isWorkingOnSlots = false }
            do {
                _ = try await link.restoreLive(snapshot)
                self.lastLiveSnapshot = nil
                self.slotStatusMessage = "Previous live shooting state restored."
                self.log("Restored live look snapshot.")
            } catch {
                self.slotError = "\(error)"
                self.slotStatusMessage = nil
            }
        }
    }

    // MARK: - 3. USB-C In-Camera RAW Conversion (FujiRawConverter)

    func connectRawConverter() {
        isRawConvBusy = true
        rawConvError = nil
        rawConvStatus = "Connecting to camera in USB RAW CONV. mode…"

        Task { [weak self] in
            guard let self else { return }
            defer { self.isRawConvBusy = false }
            await self.disconnectRawConverter()
            let transport = ImageCaptureTransport()
            let converter = FujiRawConverter(transport: transport) { msg in
                Task { @MainActor [weak self] in self?.log("RAW Conv: \(msg)") }
            }
            self.rawConverter = converter
            do {
                let info = try await converter.connect(timeout: .seconds(30))
                self.rawConvCameraInfo = info
                self.rawConvStatus = "Connected to \(info.model) (fw \(info.firmware))"
                self.log("RAW converter connected: \(info.model) \(info.firmware)")
            } catch {
                self.rawConvError = "\(error)"
                self.rawConvStatus = nil
            }
        }
    }

    func disconnectRawConverter() async {
        if let conv = rawConverter {
            await conv.disconnect()
        }
        rawConverter = nil
        rawConvCameraInfo = nil
        loadedRAFResult = nil
        loadedRAFName = nil
    }

    func loadRAFForConversion(url: URL, securityScoped: Bool = true) {
        guard let conv = rawConverter else {
            rawConvError = "Connect your camera in USB RAW CONV. mode first."
            return
        }
        isRawConvBusy = true
        rawConvError = nil
        rawConvStatus = "Uploading \(url.lastPathComponent) to camera X-Processor…"

        Task { [weak self] in
            guard let self else { return }
            let accessed = securityScoped ? url.startAccessingSecurityScopedResource() : false
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
                self.isRawConvBusy = false
            }
            do {
                let res = try await conv.loadRaf(url: url)
                self.loadedRAFResult = res
                self.loadedRAFName = url.lastPathComponent
                self.rawConvStatus = "Loaded \(url.lastPathComponent) (\(res.rafBytes / 1_048_576) MB · \(res.rafModel))"
                self.log("Uploaded RAF \(url.lastPathComponent) for X-Processor rendering")
            } catch {
                self.rawConvError = "\(error)"
                self.rawConvStatus = nil
            }
        }
    }

    func renderLoadedRAF(
        recipe: Recipe,
        exposureEV: Double,
        fullResolution: Bool,
        saveToPhotos: Bool
    ) {
        guard let conv = rawConverter, loadedRAFResult != nil else {
            rawConvError = "Load a .RAF file first."
            return
        }
        isRawConvBusy = true
        rawConvError = nil
        rawConvStatus = "Rendering \"\(recipe.name)\" on camera X-Processor…"

        Task { [weak self] in
            guard let self else { return }
            defer { self.isRawConvBusy = false }
            do {
                var settings = RenderSettings(recipe: recipe)
                if abs(exposureEV) > 0.01 {
                    settings.exposure = exposureEV
                }
                let (result, _) = try await conv.render(
                    settings,
                    layout: .filmKit,
                    start: fullResolution ? .one : .zero,
                    thumbnail: false
                )
                try FileManager.default.createDirectory(at: Self.rendersDir, withIntermediateDirectories: true)
                let stem = ((self.loadedRAFName ?? "render") as NSString).deletingPathExtension
                let safeRecipe = recipe.name.replacingOccurrences(of: " ", with: "_")
                let outURL = Self.rendersDir.appendingPathComponent("\(stem)_\(safeRecipe).\(result.kind.fileExtension)")
                try result.data.write(to: outURL, options: .atomic)

                let output = RenderedRawOutput(
                    recipeName: recipe.name,
                    imageData: result.data,
                    fileURL: outURL,
                    steps: result.steps,
                    totalMs: result.totalMs
                )
                self.renderedOutputs.insert(output, at: 0)
                self.rawConvStatus = String(format: "Rendered \"%@\" in %.2fs", recipe.name, result.totalMs / 1000)
                self.log("X-Processor rendered \(recipe.name) in \(Int(result.totalMs))ms")

                if saveToPhotos {
                    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                    if status == .authorized || status == .limited {
                        try? await PHPhotoLibrary.shared().performChanges {
                            PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: outURL)
                        }
                    }
                }
            } catch {
                self.rawConvError = "\(error)"
                self.rawConvStatus = nil
            }
        }
    }

    // MARK: - 4. BLE Settings Backup & .dat Inspector (over Koma's shared BLE link)

    func backupSettingsOverBLE(using gatt: any GATTClient, cameraName: String) {
        guard !isBackingUpBLE else { return }
        isBackingUpBLE = true
        bleBackupBytes = 0
        bleBackupError = nil
        bleBackupStatus = "Requesting camera settings backup over Bluetooth…"

        Task { [weak self] in
            guard let self else { return }
            defer { self.isBackingUpBLE = false }
            do {
                let backup = try await FujiBLEFlows.backupSettings(
                    gatt,
                    log: { msg in
                        Task { @MainActor [weak self] in self?.log("BLE Backup: \(msg)") }
                    },
                    progress: { bytes in
                        Task { @MainActor [weak self] in
                            self?.bleBackupBytes = bytes
                            self?.bleBackupStatus = "Downloading settings… \(bytes / 1024) KB"
                        }
                    }
                )
                try FileManager.default.createDirectory(at: Self.backupsDir, withIntermediateDirectories: true)
                let slug = cameraName.replacingOccurrences(of: " ", with: "-")
                let fileName = "\(slug)-\(SlotBackup.fileStamp()).dat"
                let url = Self.backupsDir.appendingPathComponent(fileName)
                try backup.data.write(to: url, options: .atomic)

                self.inspectSettingsData(backup.data, fileName: fileName)
                self.reloadSavedBackups()
                self.bleBackupStatus = String(
                    format: "Backed up %d KB in %.1fs (%@)",
                    backup.data.count / 1024,
                    backup.seconds,
                    backup.checksumOK == true ? "checksum OK" : "saved"
                )
                self.log("BLE settings backup saved to \(fileName) (\(backup.data.count) bytes)")
            } catch {
                self.bleBackupError = "\(error)"
                self.bleBackupStatus = nil
                self.log("BLE settings backup failed: \(error)")
            }
        }
    }

    func inspectSettingsFile(at url: URL, securityScoped: Bool = true) {
        let accessed = securityScoped ? url.startAccessingSecurityScopedResource() : false
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            inspectSettingsData(data, fileName: url.lastPathComponent)
        } catch {
            bleBackupError = "Could not open \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    func inspectSettingsData(_ data: Data, fileName: String) {
        inspectedFileName = fileName
        inspectedProbe = FujiSettingsFile.probe(data, includeNames: true)
        inspectedFile = try? FujiSettingsFile(data)
    }

    func reloadSavedBackups() {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: Self.backupsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            savedBackups = []
            return
        }
        let items: [SavedSettingsBackup] = urls.compactMap { url in
            guard url.pathExtension.lowercased() == "dat",
                  let data = try? Data(contentsOf: url) else { return nil }
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let probe = FujiSettingsFile.probe(data, includeNames: true)
            return SavedSettingsBackup(
                url: url,
                name: url.lastPathComponent,
                date: vals?.contentModificationDate ?? Date(),
                size: vals?.fileSize ?? data.count,
                probe: probe
            )
        }.sorted { $0.date > $1.date }
        savedBackups = items
    }

    // MARK: - Persistence helpers

    private func loadRecipes() {
        if let data = try? Data(contentsOf: Self.recipesFileURL),
           let decoded = try? JSONDecoder().decode([Recipe].self, from: data),
           !decoded.isEmpty {
            recipes = decoded
            return
        }
        recipes = Self.starterRecipes
    }

    private func persistRecipes() {
        try? FileManager.default.createDirectory(at: PhotoTransferService.libraryRoot, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(recipes) {
            try? data.write(to: Self.recipesFileURL, options: .atomic)
        }
    }

    private func log(_ msg: String) {
        print("🎞️ \(msg)")
        onLog?(msg)
    }

    static let starterRecipes: [Recipe] = [
        Recipe(
            name: "Street Chrome",
            filmSim: .classicChrome,
            grain: .weakSmall,
            colorChrome: .weak,
            colorChromeFxBlue: .off,
            whiteBalance: .daylight,
            wbShiftR: 2,
            wbShiftB: -3,
            dynamicRange: .dr200,
            highlight: -0.5,
            shadow: 1.0,
            color: 1,
            sharpness: -1,
            noiseReduction: -4,
            clarity: 0,
            why: "Warm street documentary tones with crisp shadows"
        ),
        Recipe(
            name: "Classic Cuban",
            filmSim: .classicNeg,
            grain: .strongLarge,
            colorChrome: .strong,
            colorChromeFxBlue: .strong,
            whiteBalance: .auto,
            wbShiftR: 4,
            wbShiftB: -5,
            dynamicRange: .dr400,
            highlight: -2.0,
            shadow: 1.0,
            color: 4,
            sharpness: 0,
            noiseReduction: -4,
            clarity: 0,
            why: "Rich golden nostalgia with deep filmic contrast"
        ),
        Recipe(
            name: "Reala Daylight",
            filmSim: .realaAce,
            grain: .weakSmall,
            colorChrome: .weak,
            colorChromeFxBlue: .weak,
            whiteBalance: .autoAmbience,
            wbShiftR: 1,
            wbShiftB: -1,
            dynamicRange: .dr200,
            highlight: -1.0,
            shadow: 0.5,
            color: 0,
            sharpness: 0,
            noiseReduction: -3,
            clarity: 0,
            why: "Natural skin tones and balanced everyday color"
        ),
        Recipe(
            name: "Acros Street",
            filmSim: .acrosR,
            grain: .strongSmall,
            colorChrome: .off,
            colorChromeFxBlue: .off,
            whiteBalance: .auto,
            dynamicRange: .dr200,
            highlight: 1.0,
            shadow: 2.0,
            color: 0,
            sharpness: 1,
            noiseReduction: -4,
            clarity: 2,
            why: "Punchy monochrome with red filter sky separation"
        ),
    ]

    private static func demoSnapshots(from recipes: [Recipe]) -> [SlotSnapshot] {
        recipes.prefix(7).enumerated().map { idx, r in
            let props = SlotEncoder.writes(for: PresetValues(recipe: r)).map { RawProp(id: $0.propID, bytes: $0.bytes) }
            return SlotSnapshot(slot: idx + 1, name: r.slotName, rawProps: props)
        }
    }
}
