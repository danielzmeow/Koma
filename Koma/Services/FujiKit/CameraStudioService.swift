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
#if os(iOS)
import Photos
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

struct RenderedRawOutput: Identifiable {
    let id = UUID()
    let recipeName: String
    let imageData: Data
    let fileURL: URL
    let steps: [FujiRawConverter.Step]
    let totalMs: Double
}

/// Coordinates one underlying `PTPTransport` so Recipes (`CameraLink`) and RAW Lab
/// (`FujiRawConverter`) share a single `USB RAW CONV.` session without opening duplicate
/// `ICDeviceBrowser` instances or interleaving PTP commands on the wire.
actor SharedUSBPTPTransport: PTPTransport {
    private let base: any PTPTransport
    private let ownsBaseClose: Bool
    private var isOpen: Bool
    private var isClosed = false
    private var wireBusy = false
    private var wireWaiters: [CheckedContinuation<Void, Never>] = []

    init(base: any PTPTransport, alreadyOpen: Bool = false, ownsBaseClose: Bool = true) {
        self.base = base
        self.isOpen = alreadyOpen
        self.ownsBaseClose = ownsBaseClose
    }

    private func acquireWire() async {
        if !wireBusy {
            wireBusy = true
            return
        }
        await withCheckedContinuation { cont in
            wireWaiters.append(cont)
        }
    }

    private func releaseWire() {
        if !wireWaiters.isEmpty {
            let next = wireWaiters.removeFirst()
            next.resume()
        } else {
            wireBusy = false
        }
    }

    func open(timeout: Duration) async throws {
        await acquireWire()
        defer { releaseWire() }
        try Task.checkCancellation()
        guard !isClosed else { throw CameraError.disconnected("session closed") }
        if isOpen { return }
        try await base.open(timeout: timeout)
        isOpen = true
    }

    /// Individual clients (`CameraLink.disconnect`, `FujiRawConverter.disconnect`) must not
    /// tear down the shared USB session; `CameraStudioService` closes it via `closeSession()`.
    func close() async {}

    func closeSession() async {
        await acquireWire()
        defer { releaseWire() }
        guard !isClosed else { return }
        isClosed = true
        let shouldClose = ownsBaseClose && isOpen
        isOpen = false
        if shouldClose {
            await base.close()
        }
    }

    func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        await acquireWire()
        defer { releaseWire() }
        try Task.checkCancellation()
        guard !isClosed else { throw CameraError.disconnected("session closed") }
        do {
            return try await base.transact(operation, params: params, dataOut: dataOut, timeout: timeout)
        } catch let error as CameraError {
            if case .disconnected = error {
                isOpen = false
            }
            throw error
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
    @Published private(set) var lookError: String?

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
    @Published private(set) var slotError: String?

    func clearSlotError() {
        slotError = nil
    }

    func clearSlotStatusMessage() {
        slotStatusMessage = nil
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

    /// Formats FujiKit errors (which conform to CustomStringConvertible rather than LocalizedError)
    /// into readable messages instead of default NSError domain/code strings.
    static func describeError(_ error: Error) -> String {
        if let cameraError = error as? CameraError { return cameraError.description }
        if let rawError = error as? RawConvError { return rawError.description }
        if let importError = error as? ImportError { return importError.description }
        if let bleError = error as? FujiBLEError { return bleError.description }
        if let localized = error as? LocalizedError, let desc = localized.errorDescription, !desc.isEmpty {
            return desc
        }
        return error.localizedDescription
    }

    // MARK: 3. USB-C In-Camera RAW Conversion (FujiRawConverter)

    @Published private(set) var rawConvCameraInfo: FujiRawConverter.CameraInfo?
    @Published private(set) var loadedRAFName: String?
    @Published private(set) var loadedRAFResult: FujiRawConverter.LoadResult?
    @Published private(set) var renderedOutputs: [RenderedRawOutput] = []
    @Published private(set) var isRawConvBusy = false
    @Published private(set) var isConnectingRawConv = false
    @Published private(set) var rawConvStatus: String?
    @Published private(set) var rawConvError: String?

    // MARK: 4. BLE Settings Backup & .dat Inspector (iOS)

    #if os(iOS)
    @Published private(set) var isBackingUpBLE = false
    @Published private(set) var bleBackupBytes = 0
    @Published private(set) var bleBackupStatus: String?
    @Published private(set) var bleBackupError: String?
    @Published private(set) var savedBackups: [SavedSettingsBackup] = []
    @Published private(set) var inspectedProbe: FujiSettingsFile.Probe?
    @Published private(set) var inspectedFile: FujiSettingsFile?
    @Published private(set) var inspectedFileName: String?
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

    private var sharedUSBTransport: SharedUSBPTPTransport?
    private var activeCameraLink: (any CameraLinking)?
    private var usbStateTask: Task<Void, Never>?
    private var usbConnectTask: Task<Void, Never>?
    private var rawConverter: FujiRawConverter?
    private var rawConnectTask: Task<Void, Never>?
    private let backupsDirectoryURL: URL
    private let usbLinkFactory: ((@escaping @Sendable (String) -> Void) -> any CameraLinking)?
    private let usbTransportFactory: (() -> any PTPTransport)?

    init(
        recipeDirectory: URL? = nil,
        backupsDirectory: URL? = nil,
        defaults: UserDefaults = .standard,
        cloudSyncFactory: ((RecipeSyncStore) -> any RecipeCloudSyncing)? = nil,
        usbLinkFactory: ((@escaping @Sendable (String) -> Void) -> any CameraLinking)? = nil,
        usbTransportFactory: (() -> any PTPTransport)? = nil
    ) {
        self.defaults = defaults
        self.backupsDirectoryURL = backupsDirectory ?? Self.backupsDir
        self.usbLinkFactory = usbLinkFactory
        self.usbTransportFactory = usbTransportFactory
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
        usbConnectTask?.cancel()
        rawConnectTask?.cancel()
        slotError = nil
        isConnectingUSB = true
        isWorkingOnSlots = true
        isUsingDemoUSB = true
        slotStatusMessage = String(localized: "Connecting to Demo X100VI…")

        usbConnectTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isConnectingUSB = false
                self.isWorkingOnSlots = false
                self.usbConnectTask = nil
            }
            await self.disconnectSharedUSB(clearMessages: false)
            guard !Task.isCancelled else { return }

            let link = MockCameraLink(scenario: .success, model: "X100VI")
            self.activeCameraLink = link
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
                await self.disconnectSharedUSB(clearMessages: true)
                self.log("USB recipe connection cancelled")
            } catch {
                if Task.isCancelled {
                    await self.disconnectSharedUSB(clearMessages: true)
                    return
                }
                self.isUSBConnected = false
                self.isUsingDemoUSB = false
                self.usbCameraModel = nil
                self.usbCameraFirmware = nil
                self.usbWriteStatus = nil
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
                await MainActor.run {
                    self?.usbLinkState = state
                }
            }
        }
    }

    private func connectSharedUSB(primary: SharedUSBPrimary) {
        if !isUsingDemoUSB, sharedUSBTransport != nil {
            if primary == .recipes, isUSBConnected { return }
            if primary == .rawLab, rawConvCameraInfo != nil { return }
        }
        guard !isWorkingOnSlots, !isRawConvBusy else { return }

        usbConnectTask?.cancel()
        rawConnectTask?.cancel()

        let reusingExistingSession = !isUsingDemoUSB && sharedUSBTransport != nil
        if !reusingExistingSession || !isUSBConnected {
            slotError = nil
            isConnectingUSB = true
        }
        if !reusingExistingSession || rawConvCameraInfo == nil {
            rawConvError = nil
            isConnectingRawConv = true
        }
        isWorkingOnSlots = true
        isRawConvBusy = true
        isUsingDemoUSB = false
        let waitingMessage = String(localized: "Waiting for camera in USB RAW CONV. mode…")
        if !reusingExistingSession || !isUSBConnected {
            slotStatusMessage = waitingMessage
        }
        if !reusingExistingSession || rawConvCameraInfo == nil {
            rawConvStatus = waitingMessage
        }

        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isConnectingUSB = false
                self.isConnectingRawConv = false
                self.isWorkingOnSlots = false
                self.isRawConvBusy = false
                self.usbConnectTask = nil
                self.rawConnectTask = nil
            }

            let reusableTransport = self.isUsingDemoUSB ? nil : self.sharedUSBTransport
            if reusableTransport == nil {
                await self.disconnectSharedUSB(clearMessages: false)
                guard !Task.isCancelled else { return }
                await self.onWillConnectUSB?()
                guard !Task.isCancelled else { return }
            }

            let recipeLog: @Sendable (String) -> Void = { [weak self] msg in
                Task { @MainActor [weak self] in self?.log("USB Recipe: \(msg)") }
            }
            let rawLog: @Sendable (String) -> Void = { [weak self] msg in
                Task { @MainActor [weak self] in self?.log("RAW Conv: \(msg)") }
            }

            let link: any CameraLinking
            let shared: SharedUSBPTPTransport
            if let existing = reusableTransport {
                shared = existing
                if let existingLink = self.activeCameraLink {
                    link = existingLink
                } else {
                    link = CameraLink(transport: existing, searchTimeout: .seconds(30), log: recipeLog)
                }
            } else if let usbLinkFactory = self.usbLinkFactory {
                link = usbLinkFactory(recipeLog)
                if let concrete = link as? CameraLink {
                    let existingTransport = await concrete.fujiCamera.transport
                    shared = SharedUSBPTPTransport(
                        base: existingTransport,
                        alreadyOpen: primary == .recipes,
                        ownsBaseClose: false
                    )
                } else {
                    let fallback = self.makeBaseUSBTransport()
                    shared = SharedUSBPTPTransport(base: fallback)
                }
            } else {
                let baseTransport = self.makeBaseUSBTransport()
                shared = SharedUSBPTPTransport(base: baseTransport)
                link = CameraLink(transport: shared, searchTimeout: .seconds(30), log: recipeLog)
            }

            self.sharedUSBTransport = shared

            switch primary {
            case .recipes:
                do {
                    try await self.attachRecipes(using: link)
                    try Task.checkCancellation()
                } catch is CancellationError {
                    if reusableTransport == nil {
                        await self.disconnectSharedUSB(clearMessages: true)
                    }
                    self.log("USB recipe connection cancelled")
                    return
                } catch {
                    if Task.isCancelled {
                        if reusableTransport == nil {
                            await self.disconnectSharedUSB(clearMessages: true)
                        }
                        return
                    }
                    if reusableTransport == nil {
                        await self.disconnectSharedUSB(clearMessages: false)
                    } else {
                        self.clearRecipeConnectionState()
                    }
                    self.slotError = Self.describeError(error)
                    self.slotStatusMessage = nil
                    if reusableTransport == nil {
                        self.rawConvStatus = nil
                    }
                    self.log("USB recipe connect failed: \(Self.describeError(error))")
                    return
                }

                // Reuse the already-open USB RAW CONV. session for RAW Lab without opening a second transport.
                if self.rawConvCameraInfo == nil {
                    do {
                        try await self.attachRawConverter(using: shared, log: rawLog)
                    } catch is CancellationError {
                        return
                    } catch {
                        self.rawConverter = nil
                        self.rawConvCameraInfo = nil
                        self.rawConvStatus = nil
                        self.rawConvError = Self.describeError(error)
                        self.log("Shared USB RAW Lab attach skipped: \(Self.describeError(error))")
                    }
                }

            case .rawLab:
                do {
                    try await self.attachRawConverter(using: shared, log: rawLog)
                    try Task.checkCancellation()
                } catch is CancellationError {
                    if reusableTransport == nil {
                        await self.disconnectSharedUSB(clearMessages: true)
                    }
                    self.log("RAW converter connection cancelled")
                    return
                } catch {
                    if Task.isCancelled {
                        if reusableTransport == nil {
                            await self.disconnectSharedUSB(clearMessages: true)
                        }
                        return
                    }
                    if reusableTransport == nil {
                        await self.disconnectSharedUSB(clearMessages: false)
                    } else {
                        self.clearRawConverterState()
                    }
                    self.rawConvError = Self.describeError(error)
                    self.rawConvStatus = nil
                    if reusableTransport == nil {
                        self.slotStatusMessage = nil
                    }
                    self.log("RAW converter connect failed: \(Self.describeError(error))")
                    return
                }

                // Reuse the already-open USB RAW CONV. session for Recipes without opening a second transport.
                if !self.isUSBConnected {
                    do {
                        try await self.attachRecipes(using: link)
                    } catch is CancellationError {
                        return
                    } catch {
                        self.clearRecipeConnectionState()
                        self.slotStatusMessage = nil
                        self.slotError = Self.describeError(error)
                        self.log("Shared USB Recipes attach skipped: \(Self.describeError(error))")
                    }
                }
            }
        }

        usbConnectTask = task
        rawConnectTask = task
    }

    private func makeBaseUSBTransport() -> any PTPTransport {
        if let usbTransportFactory {
            return usbTransportFactory()
        }
        let transport = ImageCaptureTransport()
        transport.startBrowsing()
        return transport
    }

    private func attachRecipes(using link: any CameraLinking) async throws {
        activeCameraLink = link
        observeUSBLinkState(link)
        try await link.connect()
        try Task.checkCancellation()
        isUSBConnected = true
        let backup = try await link.readSlots()
        try Task.checkCancellation()
        cameraSlots = backup.slots
        let info = await link.deviceInfo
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
        let name = usbCameraModel
        if writeStatus == .verified {
            if let name {
                slotStatusMessage = String(localized: "Connected to \(name)")
            } else {
                slotStatusMessage = String(localized: "Camera connected")
            }
        } else if let name {
            slotStatusMessage = String(localized: "Connected to \(name) (Read-only)")
        } else {
            slotStatusMessage = String(localized: "Camera connected (Read-only)")
        }
        log("USB recipe link ready (hardware)")
    }

    private func attachRawConverter(
        using transport: any PTPTransport,
        log rawLog: @escaping @Sendable (String) -> Void
    ) async throws {
        let converter = FujiRawConverter(transport: transport, log: rawLog)
        rawConverter = converter
        let info = try await converter.connect(timeout: .seconds(30))
        try Task.checkCancellation()
        rawConvCameraInfo = info
        rawConvError = nil
        rawConvStatus = String(localized: "Connected to \(info.model) (fw \(info.firmware))")
        log("RAW converter connected: \(info.model) \(info.firmware)")
    }

    func cancelUSBRecipeConnect() {
        cancelSharedUSBConnect()
    }

    private func cancelSharedUSBConnect() {
        usbConnectTask?.cancel()
        usbConnectTask = nil
        rawConnectTask?.cancel()
        rawConnectTask = nil
        isConnectingUSB = false
        isConnectingRawConv = false
        isWorkingOnSlots = false
        isRawConvBusy = false
        slotStatusMessage = nil
        slotError = nil
        rawConvStatus = nil
        rawConvError = nil
        Task { await disconnectSharedUSB(clearMessages: true) }
    }

    func disconnectUSBRecipes(clearMessages: Bool = true) async {
        await disconnectSharedUSB(clearMessages: clearMessages)
    }

    private func clearRecipeConnectionState() {
        usbStateTask?.cancel()
        usbStateTask = nil
        activeCameraLink = nil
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
        rawConverter = nil
        rawConvCameraInfo = nil
        loadedRAFResult = nil
        loadedRAFName = nil
    }

    private func disconnectSharedUSB(clearMessages: Bool = true) async {
        let link = activeCameraLink
        let converter = rawConverter
        let shared = sharedUSBTransport
        let wasDemo = isUsingDemoUSB

        clearRecipeConnectionState()
        clearRawConverterState()
        sharedUSBTransport = nil

        if clearMessages {
            slotStatusMessage = nil
            slotError = nil
            rawConvStatus = nil
            rawConvError = nil
        }

        if let link {
            await link.disconnect()
        }
        if let converter {
            await converter.disconnect()
        }
        if !wasDemo, let shared {
            await shared.closeSession()
        }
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
        guard !isWorkingOnSlots, !isRawConvBusy, isUSBConnected else { return }
        guard let link = activeCameraLink else {
            slotError = String(localized: "Connect a camera over USB-C first.")
            return
        }
        isWorkingOnSlots = true
        slotError = nil
        slotStatusMessage = String(localized: "Backing up current slots…")
        let expected = cameraSlots
        let directory = backupsDirectoryURL
        let backupFile = directory.appendingPathComponent("slots-\(SlotBackup.fileStamp())-\(UUID().uuidString).json")
        Task {
            defer { isWorkingOnSlots = false }
            do {
                // FujiKit invokes this before any write, including a restore. Abort if the
                // physical controls changed a slot while the comparison was on screen.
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
                    report = try await link.load(placements: [.init(slot: slot, recipe: recipe)],
                                                 protectedSlots: [], onBackup: backup, onSlot: { _ in })
                case .restore(let saved):
                    report = try await link.restore(saved, protectedSlots: [], onBackup: backup)
                }
                lastSlotReports = report.slotReports
                lastSlotReportEventID = UUID()
                slotStatusMessage = report.isClean ? String(localized: "Read-back verified.") : String(localized: "Check the slot report.")
            } catch {
                slotError = Self.describeError(error)
                slotStatusMessage = nil
                log("USB slot operation failed: \(Self.describeError(error))")
            }
            let didAttemptWrite = FileManager.default.fileExists(atPath: backupFile.path)
            if didAttemptWrite {
                lastSlotBackupURL = backupFile
                do { cameraSlots = try await link.readSlots().slots }
                catch {
                    cameraSlots = []
                    if slotError == nil {
                        slotError = String(localized: "Reconnect to reload camera slots.")
                    }
                }
            }
        }
    }

    func applyLiveLook(_ recipe: Recipe) {
        guard !isWorkingOnSlots, !isRawConvBusy else { return }
        guard let link = activeCameraLink else {
            slotError = String(localized: "Connect a camera over USB-C first.")
            return
        }
        isWorkingOnSlots = true
        slotError = nil
        slotStatusMessage = String(localized: "Applying \"\(recipe.name)\" to live C0 shooting state…")

        Task { [weak self] in
            guard let self else { return }
            defer { self.isWorkingOnSlots = false }
            do {
                let report = try await link.applyLookLive(recipe, only: nil) { snapshot in
                    Task { @MainActor [weak self] in
                        self?.lastLiveSnapshot = snapshot
                    }
                }
                self.slotStatusMessage = String(localized: "Live look applied (\(report.write.written.count)/\(report.write.attempted) props).")
                self.log("Applied live look \(recipe.name): \(report.write.line)")
            } catch {
                self.slotError = Self.describeError(error)
                self.slotStatusMessage = nil
                self.log("Live look apply failed: \(Self.describeError(error))")
            }
        }
    }

    func undoLiveLook() {
        guard !isWorkingOnSlots, !isRawConvBusy else { return }
        guard let link = activeCameraLink, let snapshot = lastLiveSnapshot else { return }
        isWorkingOnSlots = true
        slotError = nil
        slotStatusMessage = String(localized: "Restoring previous live C0 state…")

        Task { [weak self] in
            guard let self else { return }
            defer { self.isWorkingOnSlots = false }
            do {
                _ = try await link.restoreLive(snapshot)
                self.lastLiveSnapshot = nil
                self.slotStatusMessage = String(localized: "Previous live shooting state restored.")
                self.log("Restored live look snapshot.")
            } catch {
                self.slotError = Self.describeError(error)
                self.slotStatusMessage = nil
                self.log("Live look restore failed: \(Self.describeError(error))")
            }
        }
    }

    // MARK: - 3. USB-C In-Camera RAW Conversion (FujiRawConverter)

    func connectRawConverter() {
        connectSharedUSB(primary: .rawLab)
    }

    func cancelRawConverterConnect() {
        cancelSharedUSBConnect()
    }

    func disconnectRawConverter(clearMessages: Bool = true) async {
        await disconnectSharedUSB(clearMessages: clearMessages)
    }

    /// Cancels in-flight USB and RAW converter sessions and awaits disconnect for clean teardown.
    func closeAllSessions() async {
        usbConnectTask?.cancel()
        usbConnectTask = nil
        rawConnectTask?.cancel()
        rawConnectTask = nil
        isConnectingUSB = false
        isWorkingOnSlots = false
        isConnectingRawConv = false
        isRawConvBusy = false
        await disconnectSharedUSB(clearMessages: true)
    }

    /// Synchronous app-termination helper that clears state immediately and dispatches session disconnects.
    func shutdownForTermination() {
        usbConnectTask?.cancel()
        usbConnectTask = nil
        usbStateTask?.cancel()
        usbStateTask = nil
        rawConnectTask?.cancel()
        rawConnectTask = nil
        isConnectingUSB = false
        isWorkingOnSlots = false
        isConnectingRawConv = false
        isRawConvBusy = false

        let link = activeCameraLink
        let converter = rawConverter
        let shared = sharedUSBTransport
        let wasDemo = isUsingDemoUSB
        clearRecipeConnectionState()
        clearRawConverterState()
        sharedUSBTransport = nil

        if link != nil || converter != nil || shared != nil {
            Task {
                await link?.disconnect()
                await converter?.disconnect()
                if !wasDemo {
                    await shared?.closeSession()
                }
            }
        }
    }

    func loadRAFForConversion(url: URL, securityScoped: Bool = true) {
        guard !isRawConvBusy, !isWorkingOnSlots else { return }
        guard let conv = rawConverter else {
            rawConvError = String(localized: "Connect your camera in USB RAW CONV. mode first.")
            return
        }
        isRawConvBusy = true
        rawConvError = nil
        rawConvStatus = String(localized: "Uploading \(url.lastPathComponent) to camera X-Processor…")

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
                self.rawConvStatus = String(localized: "Loaded \(url.lastPathComponent) (\(res.rafBytes / 1_048_576) MB · \(res.rafModel))")
                self.log("Uploaded RAF \(url.lastPathComponent) for X-Processor rendering")
            } catch {
                self.rawConvError = Self.describeError(error)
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
        guard !isRawConvBusy, !isWorkingOnSlots else { return }
        guard let conv = rawConverter, loadedRAFResult != nil else {
            rawConvError = String(localized: "Load a .RAF file first.")
            return
        }
        isRawConvBusy = true
        rawConvError = nil
        rawConvStatus = String(localized: "Rendering \"\(recipe.name)\" on camera X-Processor…")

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
                let secs = String(format: "%.2f", result.totalMs / 1000)
                self.rawConvStatus = String(localized: "Rendered \"\(recipe.name)\" in \(secs)s")
                self.log("X-Processor rendered \(recipe.name) in \(Int(result.totalMs))ms")

                #if os(iOS)
                if saveToPhotos {
                    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                    if status == .authorized || status == .limited {
                        try? await PHPhotoLibrary.shared().performChanges {
                            PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: outURL)
                        }
                    }
                }
                #else
                _ = saveToPhotos
                #endif
            } catch {
                self.rawConvError = Self.describeError(error)
                self.rawConvStatus = nil
            }
        }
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
                self.bleBackupStatus = String(localized: "Backed up \(kb) KB in \(secs)s (\(check))")
                self.log("BLE settings backup saved to \(fileName) (\(backup.data.count) bytes)")
            } catch {
                self.bleBackupError = Self.describeError(error)
                self.bleBackupStatus = nil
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

    private static func demoSnapshots(from recipes: [Int: Recipe]) -> [SlotSnapshot] {
        (1...7).map { slot in
            let r = recipes[slot] ?? Recipe(name: "C\(slot)", filmSim: .provia)
            let props = SlotEncoder.writes(for: r).map { RawProp(id: $0.propID, bytes: $0.bytes) }
            return SlotSnapshot(slot: slot, name: r.slotName, rawProps: props)
        }
    }
}
