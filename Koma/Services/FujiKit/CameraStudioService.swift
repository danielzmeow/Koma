//
//  CameraStudioService.swift
//  Koma
//
//  Hosts the full FujiKit creative & camera-management suite:
//   1. Film Simulation Analytics (`LookCounts` on Koma library or any SD card folder)
//   2. Custom Recipes C1–C7 & Live Look (`SharedCameraSession.withSlots` / `MockCameraLink`, `SlotBackup`, `SlotFields`, `LiveControl`)
//   3. In-Camera RAW Conversion over USB-C (`SharedCameraSession.withRAW`, `FujiRawConverter`, `RAFHeader`, `RenderSettings`)
//   4. BLE Camera Settings Backup & `.dat` Inspector (`FujiBLEFlows.backupSettings` over Koma's shared BLE link + `FujiSettingsFile`)
//

import Combine
import Foundation
import FujiKit
import ImageIO
import Synchronization
#if os(iOS)
import Photos
import UIKit
#elseif os(macOS)
import AppKit
#endif

#if os(iOS)
struct SavedSettingsBackup: Identifiable, Equatable {
    let url: URL
    let name: String
    let date: Date
    let size: Int
    let probe: FujiSettingsFile.Probe

    var id: String { url.path }
}
#endif

struct SelectedRAF: Equatable, Sendable {
    let url: URL
    let fileName: String
    let fileSize: Int64
    let cameraModel: String?
    let isValidRAF: Bool
    let hasValidPayload: Bool
    let securityScoped: Bool

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }
}

struct RenderedRawOutput: Identifiable {
    let id = UUID()
    let recipeName: String
    let exposureEV: Double
    let fullResolution: Bool
    let sourceRAFURL: URL?
    let sourceRAFName: String?
    /// Pre-decoded display image (downsampled off-main) so UI never decodes 40MP JPEGs on the main thread.
    let previewImage: KomaImage?
    /// Pre-decoded small thumbnail for history lists.
    let thumbnailImage: KomaImage?
    let byteCount: Int
    let fileURL: URL
    let steps: [FujiRawConverter.Step]
    let totalMs: Double
    let cleanupUnconfirmed: Bool
}

enum RawRenderPhase: Equatable, Sendable {
    case uploading(fileName: String)
    case rendering(index: Int, total: Int, recipeName: String)
    case saving(recipeName: String)

    var label: String {
        switch self {
        case .uploading(let fileName):
            return String(localized: "Uploading \(fileName)…")
        case .rendering(let index, let total, let recipeName):
            if total > 1 {
                return String(localized: "Rendering \(index)/\(total) · \(recipeName)…")
            }
            return String(localized: "Rendering \(recipeName)…")
        case .saving(let recipeName):
            return String(localized: "Saving \(recipeName)…")
        }
    }
}

enum ActiveUSBActivity: Equatable, Sendable {
    case connecting
    case slots
    case liveLook
    case rawRender(RawRenderPhase)

    var shortLabel: String {
        switch self {
        case .connecting:
            return String(localized: "Connecting…")
        case .slots:
            return String(localized: "Busy in Recipes…")
        case .liveLook:
            return String(localized: "Busy in Live Look…")
        case .rawRender(let phase):
            return phase.label
        }
    }
}

/// Manages `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()`
/// deterministically across replacement, clearing, in-flight renders, and deallocation.
private final class SecurityScopedRAFLease: @unchecked Sendable {
    let url: URL
    private let accessed: Bool

    init(url: URL, securityScoped: Bool) {
        self.url = url
        self.accessed = securityScoped ? url.startAccessingSecurityScopedResource() : false
    }

    deinit {
        if accessed {
            url.stopAccessingSecurityScopedResource()
        }
    }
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
    @Published private(set) var lookError: String? {
        didSet {
            if let lookError, !lookError.isEmpty {
                lookErrorEventID = UUID()
            } else {
                lookErrorEventID = nil
            }
        }
    }
    @Published private(set) var lookErrorEventID: UUID?

    func clearLookError() {
        lookError = nil
    }

    // MARK: 2. Recipe Library & USB-C C1–C7 Slots + Live Look

    @Published var recipes: [Recipe] = []
    @Published private(set) var notes: [Recipe: RecipeNote] = [:]
    @Published private(set) var isICloudSyncEnabled: Bool
    @Published private(set) var recipeSyncStatus: RecipeSyncStatus

    private static let icloudSyncEnabledKey = "koma.recipes.icloudSyncEnabled"

    let recipeSyncStore: RecipeSyncStore
    private let defaults: UserDefaults
    private let recipeCloudSync: any RecipeCloudSyncing

    func saveNote(_ note: RecipeNote, for recipe: Recipe) {
        let mutation = recipeSyncStore.saveNote(note, for: recipe)
        syncRecipesFromStore()
        enqueueCloudMutation(mutation)
    }

    @Published private(set) var usbLinkState: CameraLinkState = .searching
    @Published private(set) var isUSBConnected = false
    @Published private(set) var isConnectingUSB = false
    @Published private(set) var isUsingDemoUSB = false
    @Published private(set) var usbCameraModel: String?
    @Published private(set) var usbCameraFirmware: String?
    @Published private(set) var usbWriteStatus: CameraCompatibility.USBWriteStatus?
    @Published private(set) var cameraSlots: [SlotSnapshot] = []
    @Published private(set) var lastSlotReports: [SlotReport] = []
    @Published private(set) var lastSlotReportEventID: UUID?
    @Published private(set) var lastLiveSnapshot: LiveSnapshot?
    @Published private(set) var lastSlotBackupURL: URL?
    @Published private(set) var isWorkingOnSlots = false
    @Published private(set) var slotStatusMessage: String?
    @Published private(set) var slotError: String? {
        didSet {
            if let slotError, !slotError.isEmpty {
                slotNoticeEventID = UUID()
            }
        }
    }
    @Published private(set) var slotNoticeEventID: UUID?

    /// Shared USB bus activity owner across Recipes & RAW Lab.
    @Published private(set) var activeUSBActivity: ActiveUSBActivity?

    func clearSlotError() {
        slotError = nil
    }

    var usbCameraDisplayLabel: String? {
        guard let model = usbCameraModel?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else {
            return nil
        }
        if let fw = usbCameraFirmware?.trimmingCharacters(in: .whitespacesAndNewlines), !fw.isEmpty {
            return "\(model) · fw \(fw)"
        }
        return model
    }

    var sharedUSBBadgeLabel: String? {
        if isUsingDemoUSB {
            return String(localized: "Demo X100VI")
        }
        if let model = (usbCameraModel ?? rawConvCameraInfo?.model)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !model.isEmpty {
            return String(localized: "Shared USB · \(model)")
        }
        return nil
    }

    /// Formats FujiKit errors (which conform to CustomStringConvertible rather than LocalizedError)
    /// into readable messages instead of default NSError domain/code strings.
    static func describeError(_ error: Error) -> String {
        if let sharedError = error as? SharedCameraSessionError, let desc = sharedError.errorDescription {
            return desc
        }
        if let cameraError = error as? CameraError { return cameraError.description }
        if let rawError = error as? RawConvError { return rawError.description }
        if let importError = error as? ImportError { return importError.description }
        if let bleError = error as? FujiBLEError { return bleError.description }
        if let localized = error as? LocalizedError, let desc = localized.errorDescription, !desc.isEmpty {
            return desc
        }
        return error.localizedDescription
    }

    // MARK: 3. USB-C In-Camera RAW Conversion (FujiRawConverter) & Offline-First .RAF Selection

    @Published private(set) var rawConvCameraInfo: FujiRawConverter.CameraInfo?
    @Published private(set) var selectedRAF: SelectedRAF?
    @Published private(set) var selectedRAFPreview: KomaImage?
    @Published private(set) var isInspectingSelectedRAF = false
    @Published private(set) var lastLoadedRAFResult: FujiRawConverter.LoadResult?
    @Published private(set) var renderedOutputs: [RenderedRawOutput] = []
    @Published private(set) var isRawConvBusy = false
    @Published private(set) var isRenderingRaw = false
    @Published private(set) var isConnectingRawConv = false
    @Published private(set) var rawRenderPhase: RawRenderPhase?
    @Published private(set) var rawConvStatus: String?
    @Published private(set) var rawConvNotice: String? {
        didSet {
            if let rawConvNotice, !rawConvNotice.isEmpty {
                rawConvNoticeEventID = UUID()
            } else {
                rawConvNoticeEventID = nil
            }
        }
    }
    @Published private(set) var rawConvNoticeEventID: UUID?
    @Published private(set) var rawConvError: String? {
        didSet {
            if let rawConvError, !rawConvError.isEmpty {
                rawConvErrorEventID = UUID()
            } else {
                rawConvErrorEventID = nil
            }
        }
    }
    @Published private(set) var rawConvErrorEventID: UUID?

    var loadedRAFName: String? {
        selectedRAF?.fileName
    }

    /// Non-nil when both the selected `.RAF` camera model and connected USB camera model are known and differ.
    var selectedRAFModelMismatch: (rafModel: String, cameraModel: String)? {
        guard let raf = selectedRAF,
              raf.isValidRAF,
              let rafModel = raf.cameraModel, !rafModel.isEmpty,
              let camModel = rawConvCameraInfo?.model ?? (isUsingDemoUSB ? nil : usbCameraModel),
              !camModel.isEmpty else {
            return nil
        }
        guard CameraCompatibility.modelKey(rafModel) != CameraCompatibility.modelKey(camModel) else {
            return nil
        }
        return (rafModel: rafModel, cameraModel: camModel)
    }

    func clearRawConvError() {
        rawConvError = nil
    }

    func clearRawConvNotice() {
        rawConvNotice = nil
    }

    func previewImage(forRAFURL url: URL?) -> KomaImage? {
        guard let url else { return nil }
        if selectedRAF?.url == url, let current = selectedRAFPreview {
            return current
        }
        return rafPreviewCache[url]
    }

    // MARK: 4. BLE Settings Backup & .dat Inspector (iOS)

    #if os(iOS)
    @Published private(set) var isBackingUpBLE = false
    @Published private(set) var bleBackupBytes = 0
    @Published private(set) var bleBackupStatus: String?
    @Published private(set) var bleBackupError: String?
    @Published private(set) var bleBackupEventID: UUID?
    @Published private(set) var savedBackups: [SavedSettingsBackup] = []
    @Published private(set) var inspectedProbe: FujiSettingsFile.Probe?
    @Published private(set) var inspectedFile: FujiSettingsFile?
    @Published private(set) var inspectedFileName: String?

    func clearBLEBackupError() {
        bleBackupError = nil
    }
    #endif

    /// True while any operation (connect, slot write, live C0 update, RAF upload/render) is using the shared USB link.
    var isUSBBusy: Bool {
        isConnectingUSB || isConnectingRawConv || isWorkingOnSlots || isRawConvBusy
    }

    var onLog: ((String) -> Void)?
    /// Invoked right before opening a hardware USB RAW CONV. session so Transfer can release any USB card-reader session.
    var onWillConnectUSB: (@MainActor () async -> Void)?

    private enum SharedUSBPrimary {
        case recipes
        case rawLab
    }

    private var sharedSession: SharedCameraSession?
    private var sharedSessionIsSimulated = false
    private var demoCameraLink: MockCameraLink?
    private var usbStateTask: Task<Void, Never>?
    private var usbConnectTask: Task<Void, Never>?
    private var usbOperationTask: Task<Void, Never>?
    private var usbClosing: Task<Void, Never>?
    private var usbSessionID = UUID()

    private var selectedRAFLease: SecurityScopedRAFLease?
    private var rafSelectionTask: Task<Void, Never>?
    private var rafSelectionID = UUID()
    private var rafPreviewCache: [URL: KomaImage] = [:]
    private var rafPreviewOrder: [URL] = []

    private let backupsDirectoryURL: URL
    private let rendersDirectoryURL: URL
    private let usbTransportFactory: (() -> any PTPTransport)?
    private let slotTiming: FujiCamera.Timing
    private let rawTiming: FujiRawConverter.Timing

    init(
        recipeDirectory: URL? = nil,
        backupsDirectory: URL? = nil,
        rendersDirectory: URL? = nil,
        defaults: UserDefaults = .standard,
        cloudSyncFactory: ((RecipeSyncStore) -> any RecipeCloudSyncing)? = nil,
        usbTransportFactory: (() -> any PTPTransport)? = nil,
        slotTiming: FujiCamera.Timing = .camera,
        rawTiming: FujiRawConverter.Timing = .camera
    ) {
        self.defaults = defaults
        self.backupsDirectoryURL = backupsDirectory ?? Self.backupsDir
        self.rendersDirectoryURL = rendersDirectory ?? Self.rendersDir
        self.usbTransportFactory = usbTransportFactory
        self.slotTiming = slotTiming
        self.rawTiming = rawTiming
        let directory = recipeDirectory ?? PhotoTransferService.libraryRoot
        let store = RecipeSyncStore(directory: directory, starterRecipes: Self.starterRecipes)
        self.recipeSyncStore = store

        let enabled: Bool
        if defaults.object(forKey: Self.icloudSyncEnabledKey) == nil {
            enabled = true
        } else {
            enabled = defaults.bool(forKey: Self.icloudSyncEnabledKey)
        }
        self.isICloudSyncEnabled = enabled

        let cloudSync = cloudSyncFactory?(store) ?? CloudKitRecipeSyncService(store: store)
        self.recipeCloudSync = cloudSync
        self.recipeSyncStatus = enabled ? cloudSync.status : .disabled

        self.recipes = store.recipes
        self.notes = store.notes

        cloudSync.onStatusChange = { [weak self] newStatus in
            guard let self else { return }
            self.recipeSyncStatus = self.isICloudSyncEnabled ? newStatus : .disabled
        }
        cloudSync.onStoreChanged = { [weak self] in
            self?.syncRecipesFromStore()
        }
        cloudSync.onLog = { [weak self] msg in
            self?.log(msg)
        }

        if enabled {
            cloudSync.start()
            self.recipeSyncStatus = cloudSync.status
        }

        #if os(iOS)
        reloadSavedBackups()
        #endif
    }

    // MARK: - iCloud Recipe Sync

    func setICloudSyncEnabled(_ enabled: Bool) {
        guard isICloudSyncEnabled != enabled else { return }
        isICloudSyncEnabled = enabled
        defaults.set(enabled, forKey: Self.icloudSyncEnabledKey)
        if enabled {
            recipeCloudSync.start()
            recipeSyncStatus = recipeCloudSync.status
        } else {
            recipeCloudSync.stop()
            recipeSyncStatus = .disabled
        }
    }

    func syncRecipesNow() {
        guard isICloudSyncEnabled else { return }
        recipeCloudSync.syncNow()
    }

    func handleAppDidBecomeActive() {
        guard isICloudSyncEnabled else { return }
        recipeCloudSync.handleForegroundActivation()
    }

    private func syncRecipesFromStore() {
        recipes = recipeSyncStore.recipes
        notes = recipeSyncStore.notes
    }

    private func enqueueCloudMutation(_ mutation: RecipeSyncMutation) {
        guard isICloudSyncEnabled, !mutation.isEmpty else { return }
        recipeCloudSync.enqueue(mutation: mutation)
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
                    self?.lookError = Self.describeError(error)
                    self?.isScanningLooks = false
                }
            }
        }
    }

    // MARK: - 2. Recipe Library & USB-C C1–C7 + Live Look

    func addRecipe(_ recipe: Recipe) {
        let mutation = recipeSyncStore.add(recipe)
        syncRecipesFromStore()
        enqueueCloudMutation(mutation)
    }

    func updateRecipe(_ old: Recipe, with updated: Recipe) {
        let mutation = recipeSyncStore.update(old, with: updated)
        syncRecipesFromStore()
        enqueueCloudMutation(mutation)
    }

    func deleteRecipe(_ recipe: Recipe) {
        let mutation = recipeSyncStore.delete(recipe)
        syncRecipesFromStore()
        enqueueCloudMutation(mutation)
    }

    @discardableResult
    func deleteRecipeWithUndo(_ recipe: Recipe) -> DeletedRecipeSnapshot? {
        let (mutation, snapshot) = recipeSyncStore.deleteReturningSnapshot(recipe)
        syncRecipesFromStore()
        enqueueCloudMutation(mutation)
        return snapshot
    }

    func restoreDeletedRecipe(_ snapshot: DeletedRecipeSnapshot) {
        let mutation = recipeSyncStore.restore(snapshot)
        syncRecipesFromStore()
        enqueueCloudMutation(mutation)
    }

    func duplicateRecipe(_ recipe: Recipe) {
        let mutation = recipeSyncStore.duplicate(recipe)
        syncRecipesFromStore()
        enqueueCloudMutation(mutation)
    }

    func deleteRecipes(at offsets: IndexSet) {
        let mutation = recipeSyncStore.delete(at: offsets)
        syncRecipesFromStore()
        enqueueCloudMutation(mutation)
    }

    func importRecipes(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let imported: [Recipe]
            if let list = try? JSONDecoder().decode([Recipe].self, from: data) {
                imported = list
            } else {
                let single = try Recipe.single(from: data, pathLabel: url.lastPathComponent)
                imported = [single]
            }
            let mutation = recipeSyncStore.importRecipes(imported)
            syncRecipesFromStore()
            enqueueCloudMutation(mutation)
            slotStatusMessage = String(localized: "Imported recipes from \(url.lastPathComponent)")
            slotNoticeEventID = UUID()
        } catch {
            slotError = String(localized: "Import failed: \(Self.describeError(error))")
        }
    }

    func connectDemoSlots() {
        connectDemoSlotsInternal()
    }

    func connectUSBRecipes() {
        connectSharedUSB(primary: .recipes)
    }

    private func connectDemoSlotsInternal() {
        let closing = endUSBSession()
        let sessionID = usbSessionID
        isConnectingUSB = true
        isWorkingOnSlots = true
        isUsingDemoUSB = true
        activeUSBActivity = .connecting
        slotStatusMessage = String(localized: "Connecting to Demo X100VI…")

        usbConnectTask = Task { [weak self] in
            guard let self, self.usbSessionID == sessionID else { return }
            defer {
                if self.usbSessionID == sessionID {
                    self.isConnectingUSB = false
                    self.isWorkingOnSlots = false
                    self.activeUSBActivity = nil
                    self.usbConnectTask = nil
                }
            }
            await closing?.value
            guard !Task.isCancelled, self.usbSessionID == sessionID else { return }

            let link = MockCameraLink(scenario: .success, model: "X100VI")
            self.demoCameraLink = link
            self.isUsingDemoUSB = true
            self.observeUSBLinkState(link)

            do {
                try await link.connect()
                try Task.checkCancellation()
                self.isUSBConnected = true
                let backup = try await link.readSlots()
                try Task.checkCancellation()
                self.cameraSlots = backup.slots
                self.usbCameraModel = "Demo X100VI"
                self.usbCameraFirmware = nil
                self.usbWriteStatus = .verified
                self.findBackup(serial: backup.serial, firmware: backup.firmware)
                self.slotStatusMessage = String(localized: "Demo X100VI ready · \(backup.slots.count) slots")
                self.log("USB recipe link ready (demo)")
            } catch is CancellationError {
                guard self.usbSessionID == sessionID else { return }
                await self.disconnectSharedUSB(clearMessages: true)
                self.log("USB recipe connection cancelled")
            } catch {
                guard self.usbSessionID == sessionID else { return }
                self.detachUSB(clearMessages: false)
                self.slotError = Self.describeError(error)
                self.slotStatusMessage = nil
                self.log("USB recipe connect failed: \(Self.describeError(error))")
            }
        }
    }

    private func observeUSBLinkState(_ link: any CameraLinking) {
        usbStateTask?.cancel()
        usbStateTask = Task { [weak self] in
            for await state in link.state {
                guard !Task.isCancelled else { return }
                self?.usbLinkState = state
            }
        }
    }

    private func connectSharedUSB(primary: SharedUSBPrimary) {
        if !isUsingDemoUSB, sharedSession != nil {
            if primary == .recipes, isUSBConnected { return }
            if primary == .rawLab, rawConvCameraInfo != nil { return }
        }
        guard !isUSBBusy else { return }

        // Reuse an already-open healthy SharedCameraSession when attaching the secondary
        // workspace (e.g. a RAW-only session later asked to attach Recipes), or cleanly
        // close any prior session/demo before creating a new one so no session leaks.
        let existingSession: SharedCameraSession? = isUsingDemoUSB ? nil : sharedSession
        let closing: Task<Void, Never>?
        if existingSession == nil {
            closing = endUSBSession(clearMessages: false)
        } else {
            usbConnectTask?.cancel()
            usbOperationTask?.cancel()
            closing = nil
        }
        let sessionID = usbSessionID

        if !isUSBConnected || existingSession == nil {
            slotError = nil
            isConnectingUSB = true
        }
        if rawConvCameraInfo == nil || existingSession == nil {
            rawConvError = nil
            rawConvNotice = nil
            isConnectingRawConv = true
        }
        isWorkingOnSlots = true
        isRawConvBusy = true
        isUsingDemoUSB = false
        activeUSBActivity = .connecting
        if !isUSBConnected {
            usbLinkState = .searching
        }

        let waitingMessage = String(localized: "Waiting for camera in USB RAW CONV. mode…")
        if !isUSBConnected {
            slotStatusMessage = waitingMessage
        }
        if rawConvCameraInfo == nil {
            rawConvStatus = waitingMessage
        }

        usbConnectTask = Task { [weak self] in
            guard let self, self.usbSessionID == sessionID else { return }
            defer {
                if self.usbSessionID == sessionID {
                    self.isConnectingUSB = false
                    self.isConnectingRawConv = false
                    self.isWorkingOnSlots = false
                    self.isRawConvBusy = false
                    self.activeUSBActivity = nil
                    self.usbConnectTask = nil
                }
            }

            await closing?.value
            guard !Task.isCancelled, self.usbSessionID == sessionID else { return }

            let session: SharedCameraSession
            if let existingSession {
                session = existingSession
            } else {
                await self.onWillConnectUSB?()
                guard !Task.isCancelled, self.usbSessionID == sessionID else { return }

                let baseTransport = self.makeBaseUSBTransport()
                let fresh = SharedCameraSession(
                    transport: baseTransport,
                    searchTimeout: .seconds(30),
                    slotTiming: self.slotTiming,
                    rawTiming: self.rawTiming
                )
                self.sharedSession = fresh
                self.sharedSessionIsSimulated = baseTransport is any SimulatedRAWTransport

                if let notifier = baseTransport as? any USBDisconnectNotifying {
                    notifier.setDisconnectHandler { [weak self, weak fresh] reason in
                        Task { @MainActor [weak self, weak fresh] in
                            guard let self, let fresh else { return }
                            self.handleUnexpectedUSBDisconnect(reason: reason, for: fresh)
                        }
                    }
                }
                session = fresh
            }

            do {
                switch primary {
                case .recipes:
                    let (backup, info) = try await session.withSlots { link in
                        let slots = try await link.readSlots()
                        let deviceInfo = await link.deviceInfo
                        return (slots, deviceInfo)
                    }
                    try Task.checkCancellation()
                    guard self.usbSessionID == sessionID else { return }
                    self.applyConnectedSlotInfo(backup: backup, info: info)

                    if self.rawConvCameraInfo == nil {
                        let rawInfo = try await session.withRAW { _, cameraInfo in
                            cameraInfo
                        }
                        try Task.checkCancellation()
                        guard self.usbSessionID == sessionID else { return }
                        self.applyConnectedRawInfo(rawInfo)
                    }

                case .rawLab:
                    let (rawInfo, supportsSlots): (FujiRawConverter.CameraInfo, Bool) = try await session.withRAW { converter, cameraInfo in
                        let info = await converter.deviceInfo
                        #if os(macOS)
                        let hasSlots = info.properties.contains(FujiProp.slot)
                            || CameraCompatibility.modelKey(info.model) == "XT4"
                        #else
                        let hasSlots = info.properties.contains(FujiProp.slot)
                        #endif
                        return (cameraInfo, hasSlots)
                    }
                    try Task.checkCancellation()
                    guard self.usbSessionID == sessionID else { return }
                    self.applyConnectedRawInfo(rawInfo)

                    if supportsSlots, !self.isUSBConnected {
                        let (backup, info) = try await session.withSlots { link in
                            let slots = try await link.readSlots()
                            let deviceInfo = await link.deviceInfo
                            return (slots, deviceInfo)
                        }
                        try Task.checkCancellation()
                        guard self.usbSessionID == sessionID else { return }
                        self.applyConnectedSlotInfo(backup: backup, info: info)
                    } else if !supportsSlots {
                        self.slotStatusMessage = nil
                        self.log("Shared USB RAW-only body (\(rawInfo.model)): skipped C1–C7 slot attach")
                    }
                }
            } catch is CancellationError {
                guard self.usbSessionID == sessionID else { return }
                await self.disconnectSharedUSB(clearMessages: true)
                self.log("Shared USB connection cancelled")
            } catch {
                guard self.usbSessionID == sessionID else { return }
                // Any error escaping SharedCameraSession retires the underlying session;
                // sync UI immediately so neither workspace shows a stale Connected badge.
                self.detachUSB(clearMessages: false)
                let message = Self.describeError(error)
                switch primary {
                case .recipes:
                    self.slotError = message
                    self.slotStatusMessage = nil
                    self.rawConvStatus = nil
                case .rawLab:
                    self.rawConvError = message
                    self.rawConvStatus = nil
                    self.slotStatusMessage = nil
                }
                self.log("Shared USB connect failed: \(message)")
            }
        }
    }

    private func makeBaseUSBTransport() -> any PTPTransport {
        if let usbTransportFactory {
            return usbTransportFactory()
        }
        let transport = KomaImageCaptureTransport()
        transport.trace = { [weak self] msg in
            Task { @MainActor [weak self] in self?.log(msg) }
        }
        return transport
    }

    private func applyConnectedSlotInfo(backup: SlotBackup, info: PTPDeviceInfo?) {
        cameraSlots = backup.slots
        let rawModel = info?.model ?? backup.model
        let rawFirmware = info?.deviceVersion ?? backup.firmware ?? ""
        let rawSerial = info?.serialNumber ?? backup.serial
        let trimmedModel = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFirmware = rawFirmware.trimmingCharacters(in: .whitespacesAndNewlines)
        usbCameraModel = trimmedModel.isEmpty ? nil : trimmedModel
        usbCameraFirmware = trimmedFirmware.isEmpty ? nil : trimmedFirmware
        let writeStatus = CameraCompatibility.usbWriteStatus(model: rawModel, firmware: rawFirmware)
        usbWriteStatus = writeStatus
        findBackup(serial: rawSerial, firmware: rawFirmware)
        isUSBConnected = true
        usbLinkState = .connected(model: trimmedModel.isEmpty ? "Camera" : trimmedModel)
        if writeStatus == .verified {
            if let name = usbCameraModel {
                slotStatusMessage = String(localized: "Connected to \(name)")
            } else {
                slotStatusMessage = String(localized: "Camera connected")
            }
        } else if let name = usbCameraModel {
            slotStatusMessage = String(localized: "Connected to \(name) (Read-only)")
        } else {
            slotStatusMessage = String(localized: "Camera connected (Read-only)")
        }
        log("USB recipe link ready (SharedCameraSession)")
    }

    private func applyConnectedRawInfo(_ info: FujiRawConverter.CameraInfo) {
        rawConvCameraInfo = info
        rawConvError = nil
        #if os(iOS)
        if !info.notAdvertised.isEmpty {
            let unlisted = info.notAdvertised.joined(separator: ", ")
            rawConvStatus = String(localized: "Connected to \(info.model) (fw \(info.firmware)) · Some RAW controls may be limited on iOS")
            log("RAW converter connected on iOS with unadvertised PTP codes: \(unlisted)")
        } else {
            rawConvStatus = String(localized: "Connected to \(info.model) (fw \(info.firmware))")
            log("RAW converter connected: \(info.model) \(info.firmware)")
        }
        #else
        rawConvStatus = String(localized: "Connected to \(info.model) (fw \(info.firmware))")
        log("RAW converter connected: \(info.model) \(info.firmware)")
        #endif
    }

    func cancelUSBRecipeConnect() {
        cancelSharedUSBConnect()
    }

    private func cancelSharedUSBConnect() {
        endUSBSession()
    }

    func disconnectUSBRecipes(clearMessages: Bool = true) async {
        await endUSBSession(clearMessages: clearMessages)?.value
    }

    private func handleUnexpectedUSBDisconnect(reason: String, for session: SharedCameraSession) {
        guard sharedSession === session else { return }
        log("USB-C session dropped: \(reason)")
        endUSBSession()
    }

    /// Invalidate work synchronously before another connection can take its place.
    @discardableResult
    private func endUSBSession(clearMessages: Bool = true) -> Task<Void, Never>? {
        usbConnectTask?.cancel()
        usbConnectTask = nil
        usbOperationTask?.cancel()
        usbOperationTask = nil
        return detachUSB(clearMessages: clearMessages)
    }

    private func clearRecipeConnectionState() {
        usbStateTask?.cancel()
        usbStateTask = nil
        demoCameraLink = nil
        cameraSlots = []
        lastSlotReports = []
        lastSlotReportEventID = nil
        lastLiveSnapshot = nil
        lastSlotBackupURL = nil
        isUSBConnected = false
        isUsingDemoUSB = false
        usbCameraModel = nil
        usbCameraFirmware = nil
        usbWriteStatus = nil
        usbLinkState = .searching
    }

    private func clearRawConverterState() {
        rawConvCameraInfo = nil
        lastLoadedRAFResult = nil
    }

    private func disconnectSharedUSB(clearMessages: Bool) async {
        await detachUSB(clearMessages: clearMessages)?.value
    }

    @discardableResult
    private func detachUSB(clearMessages: Bool) -> Task<Void, Never>? {
        // Rotate usbSessionID synchronously so no in-flight task or late callback from
        // the retiring session can mutate state after detachment.
        usbSessionID = UUID()
        isConnectingUSB = false
        isConnectingRawConv = false
        isWorkingOnSlots = false
        isRawConvBusy = false
        isRenderingRaw = false
        rawRenderPhase = nil
        activeUSBActivity = nil

        let session = sharedSession
        let demo = demoCameraLink

        clearRecipeConnectionState()
        clearRawConverterState()
        sharedSession = nil
        sharedSessionIsSimulated = false

        if clearMessages {
            slotStatusMessage = nil
            slotError = nil
            rawConvStatus = nil
            rawConvError = nil
            rawConvNotice = nil
        }

        if session != nil || demo != nil {
            usbClosing = Task { [usbClosing] in
                await usbClosing?.value
                await demo?.disconnect()
                await session?.close()
            }
        }
        return usbClosing
    }

    private func findBackup(serial: String?, firmware: String?) {
        guard let serial, !serial.isEmpty else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: backupsDirectoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let candidates = files.filter { $0.lastPathComponent.hasPrefix("slots-") && $0.pathExtension == "json" }
        lastSlotBackupURL = candidates.sorted { $0.lastPathComponent > $1.lastPathComponent }.first {
            guard let saved = try? SlotBackup.decode(Data(contentsOf: $0)) else { return false }
            return saved.serial == serial && saved.firmware == firmware
        }
    }

    func latestBackup() -> SlotBackup? {
        guard let url = lastSlotBackupURL else { return nil }
        do {
            let backup = try SlotBackup.decode(Data(contentsOf: url))
            try SlotBackup.validateTargets(backup.slots.map(\.slot), protected: [])
            return backup
        } catch { slotError = Self.describeError(error); return nil }
    }

    func apply(_ request: SlotChange) {
        guard !isUSBBusy, isUSBConnected else { return }

        if isUsingDemoUSB {
            applyOnDemoLink(request)
            return
        }

        guard let session = sharedSession else {
            slotError = String(localized: "Connect a camera over USB-C first.")
            return
        }

        // Pre-flight local compatibility & validation checks BEFORE entering `withSlots`
        // so obvious rejections don't retire a healthy SharedCameraSession.
        if let model = usbCameraModel {
            do {
                try CameraCompatibility.requireUSBWrite(model: model, firmware: usbCameraFirmware)
                try CameraCompatibility.requireRecipeModel(model)
                switch request.operation {
                case .write(let recipe, let slot):
                    try SlotBackup.validateTargets([slot], protected: [])
                    try recipe.validate()
                    try CameraCompatibility.requireRecipe(recipe, model: model)
                case .restore(let saved):
                    try SlotBackup.validateTargets(saved.slots.map(\.slot), protected: [])
                }
            } catch {
                slotError = Self.describeError(error)
                slotStatusMessage = nil
                log("USB slot pre-flight rejected: \(Self.describeError(error))")
                return
            }
        }

        let sessionID = usbSessionID
        isWorkingOnSlots = true
        activeUSBActivity = .slots
        slotError = nil
        slotStatusMessage = String(localized: "Backing up current slots…")
        let expected = cameraSlots
        let directory = backupsDirectoryURL
        let backupFile = directory.appendingPathComponent("slots-\(SlotBackup.fileStamp())-\(UUID().uuidString).json")
        let completedReport = Mutex<LoadReport?>(nil)

        usbOperationTask = Task { [weak self] in
            guard let self, self.usbSessionID == sessionID, !Task.isCancelled else { return }
            defer {
                if self.usbSessionID == sessionID {
                    self.isWorkingOnSlots = false
                    self.activeUSBActivity = nil
                    self.usbOperationTask = nil
                }
            }
            do {
                let backup: @Sendable (SlotBackup) throws -> Void = { fresh in
                    for slot in fresh.slots {
                        guard let old = expected.first(where: { $0.slot == slot.slot }),
                              SlotFields(snapshot: old) == SlotFields(snapshot: slot) else {
                            throw CameraError.invalid("Slot changed. Reconnect to review the new values.")
                        }
                    }
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try fresh.jsonData().write(to: backupFile, options: .atomic)
                }

                let (report, refreshedSlots): (LoadReport, [SlotSnapshot]) = try await session.withSlots { link in
                    let report: LoadReport
                    switch request.operation {
                    case .write(let recipe, let slot):
                        report = try await link.load(
                            placements: [.init(slot: slot, recipe: recipe)],
                            protectedSlots: [],
                            onBackup: backup,
                            onSlot: { _ in }
                        )
                    case .restore(let saved):
                        report = try await link.restore(saved, protectedSlots: [], onBackup: backup)
                    }
                    completedReport.withLock { $0 = report }
                    try Task.checkCancellation()
                    let slots = try await link.readSlots().slots
                    return (report, slots)
                }

                try Task.checkCancellation()
                guard self.usbSessionID == sessionID else { return }
                if FileManager.default.fileExists(atPath: backupFile.path) {
                    self.lastSlotBackupURL = backupFile
                }
                self.cameraSlots = refreshedSlots
                self.lastSlotReports = report.slotReports
                self.slotStatusMessage = report.isClean
                    ? String(localized: "Read-back verified.")
                    : String(localized: "Check the slot report.")
                self.lastSlotReportEventID = UUID()
            } catch is CancellationError {
                guard self.usbSessionID == sessionID else { return }
                let finishedReport = completedReport.withLock { $0 }
                self.detachUSB(clearMessages: false)
                if let finishedReport {
                    self.lastSlotReports = finishedReport.slotReports
                    self.lastSlotReportEventID = UUID()
                }
                self.slotStatusMessage = nil
            } catch {
                guard self.usbSessionID == sessionID else { return }
                // Any error escaping SharedCameraSession.withSlots retires the session.
                let finishedReport = completedReport.withLock { $0 }
                let hadBackup = FileManager.default.fileExists(atPath: backupFile.path)
                self.detachUSB(clearMessages: false)
                if let finishedReport {
                    // The write/restore itself succeeded before trailing readSlots() failed.
                    // Surface the slot verdict alongside the reconnect error.
                    self.lastSlotReports = finishedReport.slotReports
                    self.lastSlotReportEventID = UUID()
                    if hadBackup {
                        self.lastSlotBackupURL = backupFile
                    }
                    self.slotError = String(localized: "Slots updated, but reload failed: \(Self.describeError(error)) Reconnect to reload camera slots.")
                } else {
                    self.slotError = Self.describeError(error)
                }
                self.slotStatusMessage = nil
                self.log("USB slot operation failed: \(Self.describeError(error))")
            }
        }
    }

    private func applyOnDemoLink(_ request: SlotChange) {
        guard let link = demoCameraLink else {
            slotError = String(localized: "Connect a camera over USB-C first.")
            return
        }
        let sessionID = usbSessionID
        isWorkingOnSlots = true
        activeUSBActivity = .slots
        slotError = nil
        slotStatusMessage = String(localized: "Backing up current slots…")
        let expected = cameraSlots
        let directory = backupsDirectoryURL
        let backupFile = directory.appendingPathComponent("slots-\(SlotBackup.fileStamp())-\(UUID().uuidString).json")
        usbOperationTask = Task { [weak self] in
            guard let self, self.usbSessionID == sessionID, !Task.isCancelled else { return }
            defer {
                if self.usbSessionID == sessionID {
                    self.isWorkingOnSlots = false
                    self.activeUSBActivity = nil
                    self.usbOperationTask = nil
                }
            }
            var finishedReport: LoadReport?
            var reloadFailed = false
            do {
                let backup: @Sendable (SlotBackup) throws -> Void = { fresh in
                    for slot in fresh.slots {
                        guard let old = expected.first(where: { $0.slot == slot.slot }),
                              SlotFields(snapshot: old) == SlotFields(snapshot: slot) else {
                            throw CameraError.invalid("Slot changed. Reconnect to review the new values.")
                        }
                    }
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try fresh.jsonData().write(to: backupFile, options: .atomic)
                }
                let report: LoadReport
                switch request.operation {
                case .write(let recipe, let slot):
                    report = try await link.load(
                        placements: [.init(slot: slot, recipe: recipe)],
                        protectedSlots: [],
                        onBackup: backup,
                        onSlot: { _ in }
                    )
                case .restore(let saved):
                    report = try await link.restore(saved, protectedSlots: [], onBackup: backup)
                }
                try Task.checkCancellation()
                finishedReport = report
            } catch {
                guard self.usbSessionID == sessionID, !Task.isCancelled else { return }
                self.slotError = Self.describeError(error)
                self.slotStatusMessage = nil
                self.log("Demo slot operation failed: \(Self.describeError(error))")
            }
            guard self.usbSessionID == sessionID else { return }
            let didAttemptWrite = FileManager.default.fileExists(atPath: backupFile.path)
            if didAttemptWrite {
                self.lastSlotBackupURL = backupFile
                self.slotStatusMessage = String(localized: "Reloading camera slots…")
                do {
                    let slots = try await link.readSlots().slots
                    try Task.checkCancellation()
                    self.cameraSlots = slots
                } catch {
                    guard self.usbSessionID == sessionID, !Task.isCancelled else { return }
                    self.cameraSlots = []
                    reloadFailed = true
                }
            }
            if let finishedReport {
                self.lastSlotReports = finishedReport.slotReports
                self.slotStatusMessage = finishedReport.isClean
                    ? String(localized: "Read-back verified.")
                    : String(localized: "Check the slot report.")
                self.lastSlotReportEventID = UUID()
            }
            if reloadFailed, self.slotError == nil {
                self.slotError = String(localized: "Reconnect to reload camera slots.")
            }
        }
    }

    func applyLiveLook(_ recipe: Recipe) {
        guard !isUSBBusy, isUSBConnected else { return }

        if isUsingDemoUSB {
            applyLiveLookOnDemo(recipe)
            return
        }

        guard let session = sharedSession else {
            slotError = String(localized: "Connect a camera over USB-C first.")
            return
        }

        // Pre-flight validation BEFORE entering `withSlots` so unsupported models (e.g. X-E5)
        // surface FujiKit's exact error without retiring the live SharedCameraSession.
        do {
            try recipe.validate()
            guard !LiveLook.plan(for: recipe, only: nil).isEmpty else {
                throw CameraError.invalid("Nothing to write: this look has no live properties.")
            }
            if let model = usbCameraModel {
                try CameraCompatibility.requireLiveModel(model)
            }
        } catch {
            slotError = Self.describeError(error)
            slotStatusMessage = nil
            log("Live look pre-flight rejected: \(Self.describeError(error))")
            return
        }

        let sessionID = usbSessionID
        isWorkingOnSlots = true
        activeUSBActivity = .liveLook
        slotError = nil
        slotStatusMessage = String(localized: "Applying \"\(recipe.name)\" to live C0 shooting state…")
        let capturedSnapshot = Mutex<LiveSnapshot?>(nil)

        usbOperationTask = Task { [weak self] in
            guard let self, self.usbSessionID == sessionID, !Task.isCancelled else { return }
            defer {
                if self.usbSessionID == sessionID {
                    self.isWorkingOnSlots = false
                    self.activeUSBActivity = nil
                    self.usbOperationTask = nil
                }
            }
            do {
                let report = try await session.withSlots { link in
                    try await link.applyLookLive(recipe, only: nil) { snapshot in
                        capturedSnapshot.withLock { $0 = snapshot }
                    }
                }
                let cancelledLate = Task.isCancelled
                guard self.usbSessionID == sessionID else { return }
                if cancelledLate {
                    self.detachUSB(clearMessages: false)
                    self.slotStatusMessage = nil
                    return
                }
                guard self.isUSBConnected else { return }
                self.lastLiveSnapshot = capturedSnapshot.withLock { $0 } ?? report.before
                self.slotStatusMessage = String(localized: "Live look applied (\(report.write.written.count)/\(report.write.attempted) props).")
                self.slotNoticeEventID = UUID()
                self.log("Applied live look \(recipe.name): \(report.write.line)")
            } catch is CancellationError {
                guard self.usbSessionID == sessionID else { return }
                self.detachUSB(clearMessages: false)
                self.slotStatusMessage = nil
            } catch {
                guard self.usbSessionID == sessionID else { return }
                self.detachUSB(clearMessages: false)
                self.slotError = Self.describeError(error)
                self.slotStatusMessage = nil
                self.log("Live look apply failed: \(Self.describeError(error))")
            }
        }
    }

    private func applyLiveLookOnDemo(_ recipe: Recipe) {
        guard let link = demoCameraLink else {
            slotError = String(localized: "Connect a camera over USB-C first.")
            return
        }
        let sessionID = usbSessionID
        isWorkingOnSlots = true
        activeUSBActivity = .liveLook
        slotError = nil
        slotStatusMessage = String(localized: "Applying \"\(recipe.name)\" to live C0 shooting state…")
        let capturedSnapshot = Mutex<LiveSnapshot?>(nil)

        usbOperationTask = Task { [weak self] in
            guard let self, self.usbSessionID == sessionID, !Task.isCancelled else { return }
            defer {
                if self.usbSessionID == sessionID {
                    self.isWorkingOnSlots = false
                    self.activeUSBActivity = nil
                    self.usbOperationTask = nil
                }
            }
            do {
                let report = try await link.applyLookLive(recipe, only: nil) { snapshot in
                    capturedSnapshot.withLock { $0 = snapshot }
                }
                try Task.checkCancellation()
                guard self.usbSessionID == sessionID, self.isUSBConnected else { return }
                self.lastLiveSnapshot = capturedSnapshot.withLock { $0 } ?? report.before
                self.slotStatusMessage = String(localized: "Live look applied (\(report.write.written.count)/\(report.write.attempted) props).")
                self.slotNoticeEventID = UUID()
                self.log("Applied live look \(recipe.name): \(report.write.line)")
            } catch {
                guard self.usbSessionID == sessionID, !Task.isCancelled else { return }
                if let snap = capturedSnapshot.withLock({ $0 }), self.isUSBConnected {
                    self.lastLiveSnapshot = snap
                }
                self.slotError = Self.describeError(error)
                self.slotStatusMessage = nil
                self.log("Live look apply failed: \(Self.describeError(error))")
            }
        }
    }

    func undoLiveLook() {
        guard !isUSBBusy, isUSBConnected, let snapshot = lastLiveSnapshot else { return }

        if isUsingDemoUSB {
            undoLiveLookOnDemo(snapshot)
            return
        }

        guard let session = sharedSession else { return }
        if let model = usbCameraModel {
            do {
                try CameraCompatibility.requireLiveModel(model)
            } catch {
                slotError = Self.describeError(error)
                slotStatusMessage = nil
                return
            }
        }

        let sessionID = usbSessionID
        isWorkingOnSlots = true
        activeUSBActivity = .liveLook
        slotError = nil
        slotStatusMessage = String(localized: "Restoring previous live C0 state…")

        usbOperationTask = Task { [weak self] in
            guard let self, self.usbSessionID == sessionID, !Task.isCancelled else { return }
            defer {
                if self.usbSessionID == sessionID {
                    self.isWorkingOnSlots = false
                    self.activeUSBActivity = nil
                    self.usbOperationTask = nil
                }
            }
            do {
                _ = try await session.withSlots { link in
                    try await link.restoreLive(snapshot)
                }
                let cancelledLate = Task.isCancelled
                guard self.usbSessionID == sessionID else { return }
                if cancelledLate {
                    self.detachUSB(clearMessages: false)
                    self.slotStatusMessage = nil
                    return
                }
                self.lastLiveSnapshot = nil
                self.slotStatusMessage = String(localized: "Previous live shooting state restored.")
                self.slotNoticeEventID = UUID()
                self.log("Restored live look snapshot.")
            } catch is CancellationError {
                guard self.usbSessionID == sessionID else { return }
                self.detachUSB(clearMessages: false)
                self.slotStatusMessage = nil
            } catch {
                guard self.usbSessionID == sessionID else { return }
                self.detachUSB(clearMessages: false)
                self.slotError = Self.describeError(error)
                self.slotStatusMessage = nil
                self.log("Live look restore failed: \(Self.describeError(error))")
            }
        }
    }

    private func undoLiveLookOnDemo(_ snapshot: LiveSnapshot) {
        guard let link = demoCameraLink else { return }
        let sessionID = usbSessionID
        isWorkingOnSlots = true
        activeUSBActivity = .liveLook
        slotError = nil
        slotStatusMessage = String(localized: "Restoring previous live C0 state…")

        usbOperationTask = Task { [weak self] in
            guard let self, self.usbSessionID == sessionID, !Task.isCancelled else { return }
            defer {
                if self.usbSessionID == sessionID {
                    self.isWorkingOnSlots = false
                    self.activeUSBActivity = nil
                    self.usbOperationTask = nil
                }
            }
            do {
                _ = try await link.restoreLive(snapshot)
                try Task.checkCancellation()
                guard self.usbSessionID == sessionID else { return }
                self.lastLiveSnapshot = nil
                self.slotStatusMessage = String(localized: "Previous live shooting state restored.")
                self.slotNoticeEventID = UUID()
                self.log("Restored live look snapshot.")
            } catch {
                guard self.usbSessionID == sessionID, !Task.isCancelled else { return }
                self.slotError = Self.describeError(error)
                self.slotStatusMessage = nil
                self.log("Live look restore failed: \(Self.describeError(error))")
            }
        }
    }

    // MARK: - 3. Offline-First .RAF Selection & Single-Upload Multi-Recipe RAW Conversion

    func connectRawConverter() {
        connectSharedUSB(primary: .rawLab)
    }

    func cancelRawConverterConnect() {
        cancelSharedUSBConnect()
    }

    func disconnectRawConverter(clearMessages: Bool = true) async {
        await endUSBSession(clearMessages: clearMessages)?.value
    }

    func closeAllSessions() async {
        await endUSBSession()?.value
    }

    func shutdownForTermination() {
        clearSelectedRAF()
        endUSBSession()
    }

    /// Selects a `.RAF` file anytime (online or offline), parses `RAFHeader` and file size off-main,
    /// and decodes its embedded JPEG preview immediately without requiring an active USB connection.
    func selectRAF(url: URL, securityScoped: Bool = true) {
        guard !isRenderingRaw else { return }
        rafSelectionTask?.cancel()
        rafSelectionID = UUID()
        let selectionID = rafSelectionID

        // Clear selectedRAF synchronously before swapping/revoking the lease so renderSelectedRAF
        // can never read a stale URL paired with a new lease during rapid selection switches.
        selectedRAF = nil
        selectedRAFPreview = rafPreviewCache[url]
        let lease = SecurityScopedRAFLease(url: url, securityScoped: securityScoped)
        selectedRAFLease = lease
        rawConvError = nil
        isInspectingSelectedRAF = true

        rafSelectionTask = Task { [weak self] in
            let inspection = await Task.detached(priority: .userInitiated) {
                withExtendedLifetime(lease) {
                    Self.inspectRAFHeader(at: url)
                }
            }.value
            guard !Task.isCancelled, let self, self.rafSelectionID == selectionID else { return }

            let info = SelectedRAF(
                url: url,
                fileName: url.lastPathComponent,
                fileSize: inspection.fileSize,
                cameraModel: inspection.cameraModel,
                isValidRAF: inspection.isValidRAF,
                hasValidPayload: inspection.hasValidPayload,
                securityScoped: securityScoped
            )
            self.selectedRAF = info
            self.isInspectingSelectedRAF = false
            self.log("Selected RAF \(info.fileName) (\(info.formattedSize), model: \(info.cameraModel ?? "unknown"))")

            if self.rafPreviewCache[url] == nil {
                let preview = await Task.detached(priority: .userInitiated) {
                    withExtendedLifetime(lease) {
                        Self.decodeRAFPreview(at: url, maxPixelSize: 1800)
                    }
                }.value
                guard !Task.isCancelled, self.rafSelectionID == selectionID else { return }
                if let preview {
                    self.cacheRAFPreview(preview, for: url)
                }
                self.selectedRAFPreview = preview
            }
        }
    }

    func clearSelectedRAF() {
        guard !isRenderingRaw else { return }
        rafSelectionTask?.cancel()
        rafSelectionTask = nil
        rafSelectionID = UUID()
        selectedRAF = nil
        selectedRAFPreview = nil
        selectedRAFLease = nil
        isInspectingSelectedRAF = false
    }

    private func cacheRAFPreview(_ image: KomaImage, for url: URL) {
        rafPreviewCache[url] = image
        rafPreviewOrder.removeAll { $0 == url }
        rafPreviewOrder.append(url)
        while rafPreviewOrder.count > 8 {
            let evicted = rafPreviewOrder.removeFirst()
            rafPreviewCache.removeValue(forKey: evicted)
        }
    }

    /// Reads the `.RAF` header (first 108 bytes) and file attributes off-main, checking both
    /// `RAFHeader.model` and Fujifilm's 3-section payload structure without loading the whole file.
    nonisolated static func inspectRAFHeader(
        at url: URL
    ) -> (fileSize: Int64, cameraModel: String?, isValidRAF: Bool, hasValidPayload: Bool) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return (fileSize, nil, false, false)
        }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 108)) ?? Data()
        guard let rawModel = RAFHeader.model(header) else {
            return (fileSize, nil, false, false)
        }
        let trimmed = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let isValid = !trimmed.isEmpty

        // Mirror FujiKit's RAFHeader.hasPayload structural validation (preview, metadata, sensor sections)
        // using only header offsets + a 2-byte JPEG SOI peek so physical USB hardware rejects truncated
        // or synthetic fixtures in pre-flight without retiring SharedCameraSession.
        var hasPayload = false
        if isValid, header.count >= 108, fileSize >= 108, fileSize <= Int64(UInt32.max),
           header.prefix(16) == RAFHeader.magic + Data([32]) {
            let bytes = [UInt8](header)
            func u32BE(_ offset: Int) -> Int64 {
                (Int64(bytes[offset]) << 24)
                    | (Int64(bytes[offset + 1]) << 16)
                    | (Int64(bytes[offset + 2]) << 8)
                    | Int64(bytes[offset + 3])
            }
            var next: Int64 = 108
            var validSections = true
            for index in [84, 92, 100] {
                let offset = u32BE(index)
                let size = u32BE(index + 4)
                guard offset >= next, size >= 4, offset <= fileSize, size <= fileSize - offset else {
                    validSections = false
                    break
                }
                if index == 84 {
                    try? handle.seek(toOffset: UInt64(offset))
                    let soi = (try? handle.read(upToCount: 2)) ?? Data()
                    guard soi == Data([0xFF, 0xD8]) else {
                        validSections = false
                        break
                    }
                }
                next = offset + size
            }
            hasPayload = validSections
        }

        return (fileSize, isValid ? trimmed : nil, isValid, hasPayload)
    }

    /// Downsamples JPEG/image bytes into a display-sized `KomaImage` off the main thread.
    nonisolated static func decodeImage(from data: Data, maxPixelSize: Int) -> KomaImage? {
        let srcOpts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOpts) else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else { return nil }
        #if os(iOS)
        return UIImage(cgImage: cg)
        #else
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        #endif
    }

    /// Decodes the embedded JPEG preview from a `.RAF` without loading the entire RAW file into memory.
    nonisolated static func decodeRAFPreview(at url: URL, maxPixelSize: Int = 1800) -> KomaImage? {
        var jpegData: Data?

        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
           let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            if let header = try? handle.read(upToCount: 0x5C),
               header.count >= 0x5C,
               header.prefix(RAFHeader.magic.count) == RAFHeader.magic {
                let b = [UInt8](header[0x54..<0x5C])
                let offset = Int64(b[0]) << 24 | Int64(b[1]) << 16 | Int64(b[2]) << 8 | Int64(b[3])
                let length = Int64(b[4]) << 24 | Int64(b[5]) << 16 | Int64(b[6]) << 8 | Int64(b[7])
                if offset > 0, length > 2, offset + length <= fileSize, length <= 40_000_000 {
                    try? handle.seek(toOffset: UInt64(offset))
                    if let slice = try? handle.read(upToCount: Int(length)),
                       slice.prefix(2) == Data([0xFF, 0xD8]) {
                        jpegData = slice
                    }
                }
            }
        }

        if jpegData == nil,
           let mapped = try? Data(contentsOf: url, options: .mappedIfSafe),
           let range = ExifReader.rafEmbeddedJPEG(mapped) {
            jpegData = mapped.subdata(in: range)
        }

        guard let jpegData else { return nil }
        return decodeImage(from: jpegData, maxPixelSize: maxPixelSize)
    }

    func cancelRawRender() {
        guard isRenderingRaw else { return }
        log("Cancelling active X-Processor render…")
        usbOperationTask?.cancel()
    }

    func renderSelectedRAF(
        recipe: Recipe,
        exposureEV: Double,
        fullResolution: Bool,
        saveToPhotos: Bool
    ) {
        renderSelectedRAF(
            recipes: [recipe],
            exposureEV: exposureEV,
            fullResolution: fullResolution,
            saveToPhotos: saveToPhotos
        )
    }

    /// Uploads the selected `.RAF` once and renders all requested recipes sequentially inside one
    /// `SharedCameraSession.withRAW` turn, persisting each JPEG atomically in `beforeCleanup`
    /// before FujiKit deletes the temporary object on camera.
    func renderSelectedRAF(
        recipes targetRecipes: [Recipe],
        exposureEV: Double,
        fullResolution: Bool,
        saveToPhotos: Bool
    ) {
        guard !isUSBBusy, !isInspectingSelectedRAF else { return }
        guard let session = sharedSession, rawConvCameraInfo != nil else {
            rawConvError = String(localized: "Connect your camera in USB RAW CONV. mode first.")
            return
        }
        guard let raf = selectedRAF else {
            rawConvError = String(localized: "Select a .RAF file first.")
            return
        }
        guard !targetRecipes.isEmpty else {
            rawConvError = String(localized: "Choose at least one recipe to render.")
            return
        }

        // Pre-flight checks before entering `withRAW` so predictable local rejections
        // never retire a healthy SharedCameraSession.
        if !raf.isValidRAF {
            rawConvError = RawConvError.notRAF("no FUJIFILMCCD-RAW header").description
            return
        }
        if !sharedSessionIsSimulated && !raf.hasValidPayload {
            rawConvError = RawConvError.notRAF("Missing, overlapping or truncated RAF sections. Use an original camera file.").description
            return
        }
        if let mismatch = selectedRAFModelMismatch {
            rawConvError = RawConvError.wrongModel(raf: mismatch.rafModel, camera: mismatch.cameraModel).description
            return
        }

        let sessionID = usbSessionID
        let rendersDir = rendersDirectoryURL
        let rafURL = raf.url
        let rafName = raf.fileName
        let lease = selectedRAFLease
        let totalCount = targetRecipes.count

        isRawConvBusy = true
        isRenderingRaw = true
        rawConvError = nil
        rawConvNotice = nil
        let uploadPhase = RawRenderPhase.uploading(fileName: rafName)
        rawRenderPhase = uploadPhase
        activeUSBActivity = .rawRender(uploadPhase)
        rawConvStatus = uploadPhase.label

        struct BatchOutcome: Sendable {
            let completedCount: Int
            let savedURLs: [URL]
            let lastTotalMs: Double
            let lastRecipeName: String?
            let hadCleanupUnconfirmed: Bool
        }

        let completedCounter = Mutex(0)

        usbOperationTask = Task { [weak self] in
            guard let self, self.usbSessionID == sessionID, !Task.isCancelled else { return }
            defer {
                if self.usbSessionID == sessionID {
                    self.isRawConvBusy = false
                    self.isRenderingRaw = false
                    self.rawRenderPhase = nil
                    self.activeUSBActivity = nil
                    self.usbOperationTask = nil
                }
            }

            do {
                let outcome: BatchOutcome = try await session.withRAW { converter, _ in
                    defer { withExtendedLifetime(lease) {} }
                    let loadResult = try await converter.loadRaf(url: rafURL)
                    await MainActor.run { [weak self] in
                        guard let self, self.usbSessionID == sessionID else { return }
                        self.lastLoadedRAFResult = loadResult
                        self.log("Uploaded RAF \(rafName) (\(loadResult.rafBytes / 1_048_576) MB · \(loadResult.rafModel))")
                    }

                    var savedURLs: [URL] = []
                    var lastTotalMs: Double = 0
                    var lastRecipeName: String?
                    var hadCleanupUnconfirmed = false
                    let stem = (rafName as NSString).deletingPathExtension

                    for (idx, recipe) in targetRecipes.enumerated() {
                        try Task.checkCancellation()
                        let renderPhase = RawRenderPhase.rendering(
                            index: idx + 1,
                            total: totalCount,
                            recipeName: recipe.name
                        )
                        await MainActor.run { [weak self] in
                            guard let self, self.usbSessionID == sessionID else { return }
                            self.rawRenderPhase = renderPhase
                            self.activeUSBActivity = .rawRender(renderPhase)
                            self.rawConvStatus = renderPhase.label
                        }

                        var settings = RenderSettings(recipe: recipe)
                        if abs(exposureEV) > 0.01 {
                            settings.exposure = exposureEV
                        }

                        let safeRecipe = Self.safeFilenameComponent(recipe.name)
                        let stamp = SlotBackup.fileStamp()
                        let shortID = String(UUID().uuidString.prefix(6))
                        let persistedURL = Mutex<URL?>(nil)

                        let (result, _) = try await converter.render(
                            settings,
                            layout: .filmKit,
                            start: fullResolution ? .one : .zero,
                            thumbnail: false,
                            beforeCleanup: { data in
                                let ext = RenderedImageKind(sniffing: data).fileExtension
                                let outURL = rendersDir.appendingPathComponent("\(stem)_\(safeRecipe)_\(stamp)_\(shortID).\(ext)")
                                try FileManager.default.createDirectory(at: rendersDir, withIntermediateDirectories: true)
                                try data.write(to: outURL, options: .atomic)
                                persistedURL.withLock { $0 = outURL }
                            }
                        )

                        let outURL = persistedURL.withLock { $0 }
                            ?? rendersDir.appendingPathComponent("\(stem)_\(safeRecipe).\(result.kind.fileExtension)")
                        let preview = Self.decodeImage(from: result.data, maxPixelSize: 2048)
                        let thumbnail = Self.decodeImage(from: result.data, maxPixelSize: 240)
                        let byteCount = result.data.count

                        savedURLs.append(outURL)
                        lastTotalMs = result.totalMs
                        lastRecipeName = recipe.name
                        completedCounter.withLock { $0 += 1 }

                        await MainActor.run { [weak self] in
                            guard let self, self.usbSessionID == sessionID else { return }
                            let output = RenderedRawOutput(
                                recipeName: recipe.name,
                                exposureEV: exposureEV,
                                fullResolution: fullResolution,
                                sourceRAFURL: rafURL,
                                sourceRAFName: rafName,
                                previewImage: preview,
                                thumbnailImage: thumbnail,
                                byteCount: byteCount,
                                fileURL: outURL,
                                steps: result.steps,
                                totalMs: result.totalMs,
                                cleanupUnconfirmed: result.cleanupUnconfirmed
                            )
                            self.renderedOutputs.insert(output, at: 0)
                            self.log("X-Processor rendered \(recipe.name) in \(Int(result.totalMs))ms" + (result.cleanupUnconfirmed ? " (cleanup unconfirmed)" : ""))
                        }

                        if result.cleanupUnconfirmed {
                            // `converter.hadUncertainOutcome` is now true; SharedCameraSession will
                            // retire on return. Stop the batch here without throwing so the saved
                            // image is returned cleanly.
                            hadCleanupUnconfirmed = true
                            break
                        }
                    }

                    return BatchOutcome(
                        completedCount: savedURLs.count,
                        savedURLs: savedURLs,
                        lastTotalMs: lastTotalMs,
                        lastRecipeName: lastRecipeName,
                        hadCleanupUnconfirmed: hadCleanupUnconfirmed
                    )
                }

                // SharedCameraSession.run retires the session whenever Task.isCancelled is true
                // even if the closure returned normally. Capture this immediately.
                let cancelledLate = Task.isCancelled
                guard self.usbSessionID == sessionID else { return }

                #if os(iOS)
                if saveToPhotos, !cancelledLate, !outcome.savedURLs.isEmpty {
                    let savingPhase = RawRenderPhase.saving(recipeName: outcome.lastRecipeName ?? rafName)
                    self.rawRenderPhase = savingPhase
                    self.activeUSBActivity = .rawRender(savingPhase)
                    self.rawConvStatus = savingPhase.label
                    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                    if status == .authorized || status == .limited {
                        for url in outcome.savedURLs {
                            try? await PHPhotoLibrary.shared().performChanges {
                                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
                            }
                        }
                    }
                }
                #else
                _ = saveToPhotos
                #endif

                guard self.usbSessionID == sessionID else { return }

                if outcome.hadCleanupUnconfirmed {
                    // SharedCameraSession retired itself after the lost DeleteObject reply while
                    // preserving the already-persisted JPEG. Clear connected state cleanly so the
                    // user can one-tap Reconnect, and surface a gentle non-alarming notice.
                    self.detachUSB(clearMessages: false)
                    let notice = String(localized: "Saved safely · Reconnect camera before next render")
                    self.rawConvStatus = notice
                    self.rawConvNotice = notice
                } else if cancelledLate || Task.isCancelled {
                    // SharedCameraSession retired on late cancellation; preserve outputs and detach cleanly.
                    self.detachUSB(clearMessages: false)
                    if outcome.completedCount > 0 {
                        let notice = String(localized: "Cancelled · \(outcome.completedCount) of \(totalCount) saved · Reconnect to continue")
                        self.rawConvStatus = notice
                        self.rawConvNotice = notice
                    } else {
                        self.rawConvStatus = String(localized: "Render cancelled")
                    }
                } else if outcome.completedCount == 1, let name = outcome.lastRecipeName {
                    let secs = String(format: "%.2f", outcome.lastTotalMs / 1000)
                    self.rawConvStatus = String(localized: "Rendered \"\(name)\" in \(secs)s")
                } else {
                    self.rawConvStatus = String(localized: "Rendered \(outcome.completedCount) recipes from 1 upload")
                }
            } catch is CancellationError {
                guard self.usbSessionID == sessionID else { return }
                // SharedCameraSession stops accepting on cancellation; sync UI state cleanly
                // while keeping all already-finished renders safely in `renderedOutputs`.
                self.detachUSB(clearMessages: false)
                let finished = completedCounter.withLock { $0 }
                if finished > 0 {
                    self.rawConvStatus = String(localized: "Cancelled · \(finished) of \(totalCount) saved · Reconnect to continue")
                } else {
                    self.rawConvStatus = String(localized: "Render cancelled")
                }
                self.log("X-Processor render cancelled (\(finished)/\(totalCount) completed)")
            } catch {
                guard self.usbSessionID == sessionID else { return }
                // Any error escaping SharedCameraSession.withRAW retires the session.
                self.detachUSB(clearMessages: false)
                self.rawConvError = Self.describeError(error)
                self.rawConvStatus = nil
                self.log("X-Processor render failed: \(Self.describeError(error))")
            }
        }
    }

    private nonisolated static func safeFilenameComponent(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let collapsed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "_")
            .unicodeScalars
            .map { allowed.contains($0) ? Character($0) : "_" }
        let result = String(collapsed)
        return result.isEmpty ? "recipe" : result
    }

    #if os(iOS)
    // MARK: - 4. BLE Settings Backup & .dat Inspector (over Koma's shared BLE link)

    func backupSettingsOverBLE(using camera: RegisteredCamera?, cameraName: String) {
        guard !isBackingUpBLE else { return }
        isBackingUpBLE = true
        bleBackupBytes = 0
        bleBackupError = nil
        bleBackupStatus = String(localized: "Requesting camera settings backup over Bluetooth…")

        Task { [weak self] in
            guard let self else { return }
            defer { self.isBackingUpBLE = false }
            do {
                guard let camera else { throw FujiBLEError.notPaired }
                let backup = try await camera.backup { bytes in
                    Task { @MainActor in
                        guard self.isBackingUpBLE, bytes > self.bleBackupBytes else { return }
                        self.bleBackupBytes = bytes
                        self.bleBackupStatus = String(localized: "Downloading settings… \(bytes / 1024) KB")
                    }
                }
                try FileManager.default.createDirectory(at: Self.backupsDir, withIntermediateDirectories: true)
                let slug = cameraName.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "/", with: "-")
                let fileName = "\(slug)-\(SlotBackup.fileStamp()).dat"
                let url = Self.backupsDir.appendingPathComponent(fileName)
                try backup.data.write(to: url, options: .atomic)

                self.inspectSettingsData(backup.data, fileName: fileName)
                self.reloadSavedBackups()
                let kb = backup.data.count / 1024
                let secs = String(format: "%.1f", backup.seconds)
                let check = backup.checksumOK == true ? String(localized: "checksum OK") : String(localized: "saved")
                self.isBackingUpBLE = false
                self.bleBackupStatus = String(localized: "Backed up \(kb) KB in \(secs)s (\(check))")
                self.bleBackupEventID = UUID()
                self.log("BLE settings backup saved to \(fileName) (\(backup.data.count) bytes)")
            } catch {
                self.isBackingUpBLE = false
                self.bleBackupError = Self.describeError(error)
                self.bleBackupStatus = nil
                self.bleBackupEventID = UUID()
                self.log("BLE settings backup failed: \(Self.describeError(error))")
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
            bleBackupError = String(localized: "Could not open \(url.lastPathComponent): \(Self.describeError(error))")
            bleBackupEventID = UUID()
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

    #endif

    // MARK: - Logging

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
}

@MainActor
extension KomaNoticeCenter {
    func showSlotReports(_ reports: [SlotReport]) {
        guard !reports.isEmpty else { return }
        if reports.count == 1, let rep = reports.first {
            let title = String(localized: "C\(rep.slot) · \(rep.name)")
            switch rep.verdict {
            case .confirmed:
                showSuccess(title, detail: String(localized: "Read-back verified"), duration: .seconds(3.5))
            case .partial(let notes):
                showWarning(title, detail: notes.joined(separator: " · "), duration: .seconds(5.5))
            case .failed(let reason):
                showError(title, detail: reason, duration: .seconds(5.5))
            }
            return
        }

        let failed: [(slot: Int, name: String, reason: String)] = reports.compactMap { rep in
            if case .failed(let reason) = rep.verdict { return (rep.slot, rep.name, reason) }
            return nil
        }
        let partial: [(slot: Int, name: String, notes: [String])] = reports.compactMap { rep in
            if case .partial(let notes) = rep.verdict { return (rep.slot, rep.name, notes) }
            return nil
        }

        if let first = failed.first {
            let title: String
            let detail: String
            if failed.count == 1 {
                title = String(localized: "C\(first.slot) failed")
                detail = partial.isEmpty
                    ? first.reason
                    : String(localized: "\(first.reason) · \(partial.count) partial")
            } else {
                let slots = failed.map { "C\($0.slot)" }.joined(separator: ", ")
                title = String(localized: "\(failed.count) slots failed (\(slots))")
                detail = first.reason
            }
            showError(title, detail: detail, duration: .seconds(5.5))
        } else if let first = partial.first {
            let title: String
            let detail: String?
            if partial.count == 1 {
                title = String(localized: "C\(first.slot) · \(first.name)")
                detail = first.notes.isEmpty ? nil : first.notes.joined(separator: " · ")
            } else {
                let slots = partial.map { "C\($0.slot)" }.joined(separator: ", ")
                title = String(localized: "\(partial.count) slots partial (\(slots))")
                detail = first.notes.first
            }
            showWarning(title, detail: detail, duration: .seconds(5.5))
        } else {
            showSuccess(
                String(localized: "Restored \(reports.count) slots"),
                detail: String(localized: "Read-back verified"),
                duration: .seconds(3.5)
            )
        }
    }

    func showSlotNotice(from studio: CameraStudioService) {
        if let err = studio.slotError, !err.isEmpty {
            showError(err)
            studio.clearSlotError()
        } else if let msg = studio.slotStatusMessage, !msg.isEmpty,
                  !studio.isConnectingUSB, !studio.isWorkingOnSlots {
            let isReportSummary = msg == String(localized: "Read-back verified.")
                || msg == String(localized: "Check the slot report.")
            if !isReportSummary {
                showSuccess(msg, duration: .seconds(3.0))
            }
        }
    }
}
