import Foundation
import FujiKit
import Synchronization
import Testing
@testable import Koma

@MainActor
private final class NoopRecipeCloudSync: RecipeCloudSyncing {
    var status: RecipeSyncStatus = .disabled
    var onStatusChange: ((RecipeSyncStatus) -> Void)?
    var onStoreChanged: (() -> Void)?
    var onLog: ((String) -> Void)?

    func start() {}
    func stop() {}
    func enqueue(mutation: RecipeSyncMutation) {}
    func syncNow() {}
    func handleForegroundActivation() {}
}

/// Minimal in-memory PTPTransport simulating a Fujifilm camera in USB RAW CONV./BACKUP RESTORE mode
/// with C1–C7 custom slots and live C0 look properties.
private final class FakeUSBPTPTransport: PTPTransport, Sendable {
    struct State {
        var model: String
        var firmware: String
        var serial: String
        var selectedSlot: Int = 1
        var slotNames: [Int: Data] = [:]
        var slotProps: [Int: [UInt16: Data]] = [:]
        var liveProps: [UInt16: Data] = [:]
        var selectSlotCalls = 0
        var writePropCalls = 0
        var openCalls = 0
        var closeCalls = 0
        var activeTransacts = 0
        var maxConcurrentTransacts = 0
        var uploadedRAF: Data?
        var profile: Data = FakeRawConvCamera.sampleProfile()
        var pendingRenderHandle: UInt32?
        var nextHandle: UInt32 = 0x9000_0001
        var renderBytes: Data = FakeRawConvCamera.tinyJPEG(width: 3888, height: 2592)
    }

    private let state: Mutex<State>
    private let transactDelay: Duration?

    init(
        model: String,
        firmware: String,
        serial: String = "SN-TEST-001",
        transactDelay: Duration? = nil
    ) {
        self.transactDelay = transactDelay
        var initial = State(model: model, firmware: firmware, serial: serial)
        for slot in 1...7 {
            let baseRecipe = Recipe(
                name: "Slot \(slot)",
                filmSim: .provia,
                grain: .off,
                colorChrome: .off,
                colorChromeFxBlue: .off,
                whiteBalance: .auto,
                wbShiftR: 0,
                wbShiftB: 0,
                dynamicRange: .dr100,
                highlight: 0,
                shadow: 0,
                color: 0,
                sharpness: 0,
                noiseReduction: 0,
                clarity: 0
            )
            initial.slotNames[slot] = PTPPack.string(baseRecipe.slotName)
            var props: [UInt16: Data] = [:]
            for write in SlotEncoder.writes(for: baseRecipe) {
                props[write.propID] = write.bytes
            }
            initial.slotProps[slot] = props
        }
        let initialLiveRecipe = Recipe(name: "Live", filmSim: .provia, dynamicRange: .dr100)
        for write in LiveLook.plan(for: initialLiveRecipe, only: nil) {
            initial.liveProps[write.propID] = write.bytes
        }
        self.state = Mutex(initial)
    }

    var selectSlotCalls: Int { state.withLock { $0.selectSlotCalls } }
    var writePropCalls: Int { state.withLock { $0.writePropCalls } }
    var openCalls: Int { state.withLock { $0.openCalls } }
    var closeCalls: Int { state.withLock { $0.closeCalls } }
    var maxConcurrentTransacts: Int { state.withLock { $0.maxConcurrentTransacts } }

    func mutateSlotName(_ slot: Int, to name: String) {
        state.withLock { $0.slotNames[slot] = PTPPack.string(name) }
    }

    func livePropValue(_ id: UInt16) -> Data? {
        state.withLock { $0.liveProps[id] }
    }

    func open(timeout: Duration) async throws {
        state.withLock { $0.openCalls += 1 }
    }

    func close() async {
        state.withLock { $0.closeCalls += 1 }
    }

    func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        state.withLock { s in
            s.activeTransacts += 1
            if s.activeTransacts > s.maxConcurrentTransacts {
                s.maxConcurrentTransacts = s.activeTransacts
            }
        }
        defer {
            state.withLock { s in
                s.activeTransacts -= 1
            }
        }
        if let transactDelay {
            try await Task.sleep(for: transactDelay)
        }
        switch operation {
        case PTP.Op.getDeviceInfo:
            let data = state.withLock { s -> Data in
                var info = PTPDeviceInfo()
                info.manufacturer = "FUJIFILM"
                info.model = s.model
                info.deviceVersion = s.firmware
                info.serialNumber = s.serial
                info.operations = [
                    0x1001, 0x1002, 0x1003,
                    FujiRawConverter.Op.getObjectHandles,
                    FujiRawConverter.Op.getObject,
                    FujiRawConverter.Op.getThumb,
                    FujiRawConverter.Op.deleteObject,
                    0x1015, 0x1016,
                    FujiRawConverter.Op.sendObjectInfo,
                    FujiRawConverter.Op.sendObject2,
                ]
                info.properties = [
                    FujiProp.usbMode,
                    FujiProp.slot,
                    FujiProp.name,
                    FujiRawConverter.Prop.startConversion,
                    FujiRawConverter.Prop.profile,
                ] + FujiProp.slotBlock + Array(LiveLook.writableCodes)
                return info.encoded()
            }
            return PTPResult(code: PTP.Response.ok, data: data)

        case PTP.Op.getDevicePropValue:
            guard let rawID = params.first else {
                return PTPResult(code: PTP.Response.parameterNotSupported)
            }
            let propID = UInt16(truncatingIfNeeded: rawID)
            let value: Data? = state.withLock { s in
                if propID == FujiProp.usbMode {
                    return PTPPack.u16(6)
                }
                if propID == FujiRawConverter.Prop.profile {
                    return s.uploadedRAF != nil ? s.profile : nil
                }
                if propID == FujiProp.slot {
                    return PTPPack.u16(s.selectedSlot)
                }
                if propID == FujiProp.name {
                    return s.slotNames[s.selectedSlot]
                }
                if FujiProp.slotBlock.contains(propID) {
                    return s.slotProps[s.selectedSlot]?[propID]
                }
                return s.liveProps[propID]
            }
            guard let value else {
                return PTPResult(code: PTP.Response.devicePropNotSupported)
            }
            return PTPResult(code: PTP.Response.ok, data: value)

        case PTP.Op.setDevicePropValue:
            guard let rawID = params.first, let dataOut else {
                return PTPResult(code: PTP.Response.parameterNotSupported)
            }
            let propID = UInt16(truncatingIfNeeded: rawID)
            let ok: Bool = state.withLock { s in
                if propID == FujiRawConverter.Prop.profile {
                    guard s.uploadedRAF != nil, dataOut.count == s.profile.count else { return false }
                    s.profile = dataOut
                    return true
                }
                if propID == FujiRawConverter.Prop.startConversion {
                    guard s.uploadedRAF != nil else { return false }
                    s.pendingRenderHandle = s.nextHandle
                    s.nextHandle += 1
                    return true
                }
                if propID == FujiProp.slot {
                    guard dataOut.count >= 2 else { return false }
                    let slot = Int(UInt16(dataOut[0]) | (UInt16(dataOut[1]) << 8))
                    guard (1...7).contains(slot) else { return false }
                    s.selectedSlot = slot
                    s.selectSlotCalls += 1
                    return true
                }
                s.writePropCalls += 1
                if propID == FujiProp.name {
                    s.slotNames[s.selectedSlot] = dataOut
                    return true
                }
                if FujiProp.slotBlock.contains(propID) {
                    var slotDict = s.slotProps[s.selectedSlot] ?? [:]
                    slotDict[propID] = dataOut
                    s.slotProps[s.selectedSlot] = slotDict
                    return true
                }
                if LiveLook.writableCodes.contains(propID) {
                    s.liveProps[propID] = dataOut
                    return true
                }
                return false
            }
            return PTPResult(code: ok ? PTP.Response.ok : PTP.Response.devicePropNotSupported)

        case FujiRawConverter.Op.sendObjectInfo:
            return PTPResult(code: PTP.Response.ok)

        case FujiRawConverter.Op.sendObject2:
            guard let dataOut, !dataOut.isEmpty else {
                return PTPResult(code: PTP.Response.generalError)
            }
            state.withLock { s in
                s.uploadedRAF = dataOut
                s.profile = FakeRawConvCamera.sampleProfile()
                s.pendingRenderHandle = nil
            }
            return PTPResult(code: PTP.Response.ok)

        case FujiRawConverter.Op.getObjectHandles:
            let handlesData: Data = state.withLock { s in
                var out = Data()
                if let handle = s.pendingRenderHandle {
                    var count = UInt32(1).littleEndian
                    var h = handle.littleEndian
                    out.append(Data(bytes: &count, count: 4))
                    out.append(Data(bytes: &h, count: 4))
                } else {
                    var count = UInt32(0).littleEndian
                    out.append(Data(bytes: &count, count: 4))
                }
                return out
            }
            return PTPResult(code: PTP.Response.ok, data: handlesData)

        case FujiRawConverter.Op.getObject:
            let bytes = state.withLock { $0.renderBytes }
            return PTPResult(code: PTP.Response.ok, data: bytes)

        case FujiRawConverter.Op.deleteObject:
            state.withLock { s in
                if let h = params.first, s.pendingRenderHandle == h {
                    s.pendingRenderHandle = nil
                }
            }
            return PTPResult(code: PTP.Response.ok)

        default:
            return PTPResult(code: PTP.Response.operationNotSupported)
        }
    }
}

@MainActor
@Suite(.serialized)
struct USBSlotTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KomaUSBSlotTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeStudio(
        dir: URL,
        transport: FakeUSBPTPTransport
    ) -> CameraStudioService {
        let suite = "KomaUSBSlotTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(false, forKey: "koma.recipes.icloudSyncEnabled")
        return CameraStudioService(
            recipeDirectory: dir.appendingPathComponent("Recipes", isDirectory: true),
            backupsDirectory: dir.appendingPathComponent("Backups", isDirectory: true),
            defaults: defaults,
            cloudSyncFactory: { _ in NoopRecipeCloudSync() },
            usbLinkFactory: { log in
                CameraLink(transport: transport, timing: .immediate, searchTimeout: .seconds(5), log: log)
            }
        )
    }

    private func makeSharedTransportStudio(
        dir: URL,
        transport: FakeUSBPTPTransport
    ) -> CameraStudioService {
        let suite = "KomaUSBSharedTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(false, forKey: "koma.recipes.icloudSyncEnabled")
        return CameraStudioService(
            recipeDirectory: dir.appendingPathComponent("Recipes", isDirectory: true),
            backupsDirectory: dir.appendingPathComponent("Backups", isDirectory: true),
            defaults: defaults,
            cloudSyncFactory: { _ in NoopRecipeCloudSync() },
            usbTransportFactory: { transport }
        )
    }

    private func waitUntil(
        timeout: Duration = .seconds(3),
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return condition()
    }

    @Test func describeErrorReturnsHumanReadableFujiKitMessages() {
        let invalid = CameraError.invalid("FujiKit hasn't verified look loading for X-E5 yet.")
        #expect(CameraStudioService.describeError(invalid) == invalid.description)
        #expect(!CameraStudioService.describeError(invalid).contains("CameraError error 4"))

        #expect(CameraStudioService.describeError(CameraError.noCamera) == CameraError.noCamera.description)
        #expect(CameraStudioService.describeError(RawConvError.noRafLoaded) == RawConvError.noRafLoaded.description)
        #expect(CameraStudioService.describeError(ImportError.noCamera("Missing")) == "Missing")
        #expect(CameraStudioService.describeError(FujiBLEError.notPaired) == FujiBLEError.notPaired.description)
    }

    @Test func xe5VerifiedFirmwareWritesAndRestoresSlotCleanly() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X-E5", firmware: "1.12", serial: "XE5-12345")
        let studio = makeStudio(dir: dir, transport: transport)

        studio.connectUSBRecipes()
        let connected = await waitUntil { studio.isUSBConnected && !studio.isConnectingUSB }
        #expect(connected)
        #expect(studio.slotError == nil)
        #expect(studio.usbCameraModel == "X-E5")
        #expect(studio.usbCameraFirmware == "1.12")
        #expect(studio.usbWriteStatus == .verified)
        #expect(studio.usbCameraDisplayLabel == "X-E5 · fw 1.12")
        #expect(studio.cameraSlots.count == 7)

        let targetRecipe = Recipe(
            name: "Classic Cuban",
            filmSim: .classicNeg,
            grain: .strongLarge,
            colorChrome: .strong,
            colorChromeFxBlue: .strong,
            whiteBalance: .auto,
            wbShiftR: 4,
            wbShiftB: -5,
            dynamicRange: .dr100,
            highlight: -2.0,
            shadow: 1.0,
            color: 4,
            sharpness: 0,
            noiseReduction: -4,
            clarity: 0
        )

        studio.apply(SlotChange(operation: .write(targetRecipe, 1)))
        let wrote = await waitUntil { !studio.isWorkingOnSlots }
        #expect(wrote)
        #expect(studio.slotError == nil)
        #expect(studio.lastSlotReports.first?.isConfirmed == true)
        #expect(studio.lastSlotBackupURL != nil)
        #expect(studio.cameraSlots.first(where: { $0.slot == 1 })?.name == targetRecipe.slotName)

        let savedBackup = try #require(studio.latestBackup())
        studio.apply(SlotChange(operation: .restore(savedBackup)))
        let restored = await waitUntil { !studio.isWorkingOnSlots }
        #expect(restored)
        #expect(studio.slotError == nil)
        #expect(studio.cameraSlots.first(where: { $0.slot == 1 })?.name == "Slot 1")

        await studio.disconnectUSBRecipes()
    }

    @Test func x100viAppliesAndUndoesLiveLookWhileXE5ReportsReadableLiveGate() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let x100viTransport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "X100VI-LIVE")
        let x100viStudio = makeStudio(dir: dir.appendingPathComponent("x100vi"), transport: x100viTransport)

        x100viStudio.connectUSBRecipes()
        let x100viConnected = await waitUntil { x100viStudio.isUSBConnected && !x100viStudio.isConnectingUSB }
        #expect(x100viConnected)
        #expect(x100viStudio.usbWriteStatus == .verified)

        let originalSim = x100viTransport.livePropValue(LiveProps.filmSimulation.code)
        let recipe = Recipe(name: "Acros Street", filmSim: .acrosR, dynamicRange: .dr100)

        x100viStudio.applyLiveLook(recipe)
        let applied = await waitUntil { !x100viStudio.isWorkingOnSlots }
        #expect(applied)
        #expect(x100viStudio.slotError == nil)
        #expect(x100viStudio.lastLiveSnapshot != nil)
        #expect(x100viTransport.livePropValue(LiveProps.filmSimulation.code) != originalSim)

        x100viStudio.undoLiveLook()
        let undone = await waitUntil { !x100viStudio.isWorkingOnSlots }
        #expect(undone)
        #expect(x100viStudio.slotError == nil)
        #expect(x100viStudio.lastLiveSnapshot == nil)
        #expect(x100viTransport.livePropValue(LiveProps.filmSimulation.code) == originalSim)
        await x100viStudio.disconnectUSBRecipes()

        // FujiKit v0.3.0 intentionally gates live C0 looks to X100VI; X-E5 should surface a readable error.
        let xe5Transport = FakeUSBPTPTransport(model: "X-E5", firmware: "1.12", serial: "XE5-LIVE")
        let xe5Studio = makeStudio(dir: dir.appendingPathComponent("xe5"), transport: xe5Transport)
        xe5Studio.connectUSBRecipes()
        let xe5Connected = await waitUntil { xe5Studio.isUSBConnected && !xe5Studio.isConnectingUSB }
        #expect(xe5Connected)

        xe5Studio.applyLiveLook(recipe)
        let xe5Finished = await waitUntil { !xe5Studio.isWorkingOnSlots }
        #expect(xe5Finished)
        let liveError = try #require(xe5Studio.slotError)
        #expect(liveError.contains("X-E5"))
        #expect(!liveError.contains("CameraError error 4"))
        await xe5Studio.disconnectUSBRecipes()
    }

    @Test func unverifiedFirmwareShowsReadableErrorWithoutRedundantReadAll() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X-E5", firmware: "1.20", serial: "XE5-UNVERIFIED")
        let studio = makeStudio(dir: dir, transport: transport)

        studio.connectUSBRecipes()
        let connected = await waitUntil { studio.isUSBConnected && !studio.isConnectingUSB }
        #expect(connected)
        #expect(studio.usbWriteStatus == .readOnly)
        #expect(studio.slotStatusMessage?.contains("Read-only") == true)

        let selectsBeforeApply = transport.selectSlotCalls
        let writesBeforeApply = transport.writePropCalls

        let recipe = Recipe(name: "Street Chrome", filmSim: .classicChrome, dynamicRange: .dr100)
        studio.apply(SlotChange(operation: .write(recipe, 1)))
        let finished = await waitUntil { !studio.isWorkingOnSlots }
        #expect(finished)

        let errorMessage = try #require(studio.slotError)
        #expect(errorMessage.contains("1.20"))
        #expect(errorMessage.contains("read-only"))
        #expect(!errorMessage.contains("CameraError error 4"))
        #expect(studio.lastSlotBackupURL == nil)
        #expect(transport.selectSlotCalls == selectsBeforeApply)
        #expect(transport.writePropCalls == writesBeforeApply)

        await studio.disconnectUSBRecipes()
    }

    @Test func slotModifiedBeforeWriteAbortsWithReadableMessage() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X-E5", firmware: "1.12", serial: "XE5-DRIFT")
        let studio = makeStudio(dir: dir, transport: transport)

        studio.connectUSBRecipes()
        let connected = await waitUntil { studio.isUSBConnected && !studio.isConnectingUSB }
        #expect(connected)

        // Simulate physical dial change on the body while SlotReview was on screen.
        transport.mutateSlotName(1, to: "Dial Changed")
        let writesBeforeApply = transport.writePropCalls

        let recipe = Recipe(name: "Street Chrome", filmSim: .classicChrome, dynamicRange: .dr100)
        studio.apply(SlotChange(operation: .write(recipe, 1)))
        let finished = await waitUntil { !studio.isWorkingOnSlots }
        #expect(finished)

        #expect(studio.slotError == "Slot changed. Reconnect to review the new values.")
        #expect(studio.lastSlotBackupURL == nil)
        #expect(transport.writePropCalls == writesBeforeApply)

        await studio.disconnectUSBRecipes()
    }

    @Test func recipesConnectionIsReusedByRawLabOverSingleUSBTransport() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "X100VI-SHARED")
        let studio = makeSharedTransportStudio(dir: dir, transport: transport)

        studio.connectUSBRecipes()
        let ready = await waitUntil { studio.isUSBConnected && studio.rawConvCameraInfo != nil && !studio.isUSBBusy }
        #expect(ready)
        #expect(transport.openCalls == 1)
        #expect(transport.closeCalls == 0)
        #expect(studio.cameraSlots.count == 7)
        #expect(studio.rawConvCameraInfo?.model == "X100VI")

        // Calling connectRawConverter while already sharing the session should not reopen USB.
        studio.connectRawConverter()
        #expect(transport.openCalls == 1)

        // Load and render a .RAF using the already-open shared USB session.
        let rafURL = dir.appendingPathComponent("DSCF0001.RAF")
        try FakeRawConvCamera.tinyRAF(model: "X100VI").write(to: rafURL)
        studio.loadRAFForConversion(url: rafURL, securityScoped: false)
        let loaded = await waitUntil { studio.loadedRAFResult != nil && !studio.isUSBBusy }
        #expect(loaded)
        #expect(studio.rawConvError == nil)

        let recipe = Recipe(name: "Classic Cuban", filmSim: .classicNeg, dynamicRange: .dr100)
        studio.renderLoadedRAF(recipe: recipe, exposureEV: 0, fullResolution: false, saveToPhotos: false)
        let rendered = await waitUntil { !studio.renderedOutputs.isEmpty && !studio.isUSBBusy }
        #expect(rendered)
        #expect(studio.rawConvError == nil)
        #expect(transport.openCalls == 1)

        // Disconnecting from RAW Lab closes the single shared session and clears both workspaces.
        await studio.disconnectRawConverter()
        #expect(transport.closeCalls == 1)
        #expect(!studio.isUSBConnected)
        #expect(studio.rawConvCameraInfo == nil)
        #expect(studio.cameraSlots.isEmpty)
    }

    @Test func rawLabConnectionIsReusedByRecipesOverSingleUSBTransport() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X-E5", firmware: "1.12", serial: "XE5-SHARED")
        let studio = makeSharedTransportStudio(dir: dir, transport: transport)

        studio.connectRawConverter()
        let ready = await waitUntil { studio.rawConvCameraInfo != nil && studio.isUSBConnected && !studio.isUSBBusy }
        #expect(ready)
        #expect(transport.openCalls == 1)
        #expect(studio.cameraSlots.count == 7)
        #expect(studio.usbCameraModel == "X-E5")

        // Recipes can immediately write a slot on the connection opened by RAW Lab.
        let recipe = Recipe(name: "Reala Walk", filmSim: .realaAce, dynamicRange: .dr100)
        studio.apply(SlotChange(operation: .write(recipe, 2)))
        let wrote = await waitUntil { !studio.isUSBBusy }
        #expect(wrote)
        #expect(studio.slotError == nil)
        #expect(studio.cameraSlots.first(where: { $0.slot == 2 })?.name == recipe.slotName)
        #expect(transport.openCalls == 1)

        await studio.disconnectUSBRecipes()
        #expect(transport.closeCalls == 1)
        #expect(!studio.isUSBConnected)
        #expect(studio.rawConvCameraInfo == nil)
    }

    @Test func sharedTransportSerializesConcurrentTransactions() async throws {
        let transport = FakeUSBPTPTransport(
            model: "X100VI",
            firmware: "1.32",
            transactDelay: .milliseconds(20)
        )
        let shared = SharedUSBPTPTransport(base: transport)
        try await shared.open(timeout: .seconds(2))

        try await withThrowingTaskGroup(of: PTPResult.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try await shared.command(PTP.Op.getDeviceInfo)
                }
            }
            for try await result in group {
                #expect(result.isOK)
            }
        }

        #expect(transport.openCalls == 1)
        #expect(transport.maxConcurrentTransacts == 1)
        await shared.closeSession()
        #expect(transport.closeCalls == 1)
    }
}
