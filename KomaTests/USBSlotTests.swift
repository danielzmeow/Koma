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

/// Minimal in-memory simulated PTPTransport emulating a Fujifilm camera in
/// USB RAW CONV./BACKUP RESTORE mode with C1–C7 custom slots, live C0 look
/// properties, and in-camera RAW conversion.
private final class FakeUSBPTPTransport: SimulatedRAWTransport, USBDisconnectNotifying, Sendable {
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
        var sendObject2Calls = 0
        var startConversionCalls = 0
        var deleteObjectCalls = 0
        var activeTransacts = 0
        var maxConcurrentTransacts = 0
        var uploadedRAF: Data?
        var profile: Data = FakeRawConvCamera.sampleProfile()
        var pendingRenderHandle: UInt32?
        var nextHandle: UInt32 = 0x9000_0001
        var renderBytes: Data = FakeRawConvCamera.Config().renderBytes
        var loseDeleteReply = false
        var supportsSlotEditing = true
        var failOnLivePropWrite = false
        var disconnectHandler: (@Sendable (String) -> Void)?
        var onStartConversion: (@Sendable (Int) async throws -> Void)?
        var onDeleteObject: (@Sendable () async throws -> Void)?
        var onSelectSlot: (@Sendable (Int) async throws -> Void)?
    }

    private let state: Mutex<State>
    private let transactDelay: Duration?
    private let openDelay: Duration?
    private let nextTransaction = Mutex<(@Sendable () async throws -> Void)?>(nil)

    func interceptNextTransaction(_ operation: @escaping @Sendable () async throws -> Void) {
        nextTransaction.withLock { $0 = operation }
    }

    func setOnStartConversion(_ hook: (@Sendable (Int) async throws -> Void)?) {
        state.withLock { $0.onStartConversion = hook }
    }

    func setOnDeleteObject(_ hook: (@Sendable () async throws -> Void)?) {
        state.withLock { $0.onDeleteObject = hook }
    }

    func setOnSelectSlot(_ hook: (@Sendable (Int) async throws -> Void)?) {
        state.withLock { $0.onSelectSlot = hook }
    }

    func setLoseDeleteReply(_ lose: Bool) {
        state.withLock { $0.loseDeleteReply = lose }
    }

    func setFailOnLivePropWrite(_ fail: Bool) {
        state.withLock { $0.failOnLivePropWrite = fail }
    }

    func mutateSerial(to newSerial: String) {
        state.withLock { $0.serial = newSerial }
    }

    init(
        model: String,
        firmware: String,
        serial: String = "SN-TEST-001",
        supportsSlotEditing: Bool = true,
        transactDelay: Duration? = nil,
        openDelay: Duration? = nil
    ) {
        self.transactDelay = transactDelay
        self.openDelay = openDelay
        var initial = State(model: model, firmware: firmware, serial: serial)
        initial.supportsSlotEditing = supportsSlotEditing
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
    var sendObject2Calls: Int { state.withLock { $0.sendObject2Calls } }
    var startConversionCalls: Int { state.withLock { $0.startConversionCalls } }
    var deleteObjectCalls: Int { state.withLock { $0.deleteObjectCalls } }
    var maxConcurrentTransacts: Int { state.withLock { $0.maxConcurrentTransacts } }

    func mutateSlotName(_ slot: Int, to name: String) {
        state.withLock { $0.slotNames[slot] = PTPPack.string(name) }
    }

    func livePropValue(_ id: UInt16) -> Data? {
        state.withLock { $0.liveProps[id] }
    }

    func setDisconnectHandler(_ handler: (@Sendable (String) -> Void)?) {
        state.withLock { $0.disconnectHandler = handler }
    }

    func simulateUnexpectedDisconnect(_ reason: String = "Camera disconnected from USB-C.") {
        let handler = state.withLock { $0.disconnectHandler }
        handler?(reason)
    }

    func open(timeout: Duration) async throws {
        state.withLock { $0.openCalls += 1 }
        if let openDelay {
            try await Task.sleep(for: openDelay)
        }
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
        let intercept = nextTransaction.withLock { operation in
            defer { operation = nil }
            return operation
        }
        try await intercept?()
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
                var props: [UInt16] = [
                    FujiProp.usbMode,
                    FujiRawConverter.Prop.startConversion,
                    FujiRawConverter.Prop.profile,
                ]
                if s.supportsSlotEditing {
                    props += [FujiProp.slot, FujiProp.name] + FujiProp.slotBlock + Array(LiveLook.writableCodes)
                }
                info.properties = props
                return info.encoded()
            }
            return PTPResult(code: PTP.Response.ok, data: data)

        case PTP.Op.getDevicePropValue:
            guard let rawID = params.first else {
                return PTPResult(code: PTP.Response.parameterNotSupported)
            }
            let propID = UInt16(truncatingIfNeeded: rawID)
            let rejectUnadvertisedSlot: Bool = state.withLock { s in
                propID == FujiProp.slot && !s.supportsSlotEditing
            }
            if rejectUnadvertisedSlot {
                throw CameraError.transport("Unadvertised property 0xD18C rejected by ImageCaptureCore")
            }
            let value: Data? = state.withLock { s in
                if propID == FujiProp.usbMode {
                    return PTPPack.u16(6)
                }
                if propID == FujiRawConverter.Prop.profile {
                    return s.uploadedRAF != nil ? s.profile : nil
                }
                if propID == FujiProp.slot {
                    return s.supportsSlotEditing ? PTPPack.u16(s.selectedSlot) : nil
                }
                if propID == FujiProp.name {
                    return s.supportsSlotEditing ? s.slotNames[s.selectedSlot] : nil
                }
                if FujiProp.slotBlock.contains(propID) {
                    return s.supportsSlotEditing ? s.slotProps[s.selectedSlot]?[propID] : nil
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
            if propID == FujiRawConverter.Prop.startConversion {
                let (callNumber, hook): (Int, (@Sendable (Int) async throws -> Void)?) = state.withLock { s in
                    s.startConversionCalls += 1
                    return (s.startConversionCalls, s.onStartConversion)
                }
                try await hook?(callNumber)
            }
            if propID == FujiProp.slot {
                let (nextCount, hook): (Int, (@Sendable (Int) async throws -> Void)?) = state.withLock { s in
                    (s.selectSlotCalls + 1, s.onSelectSlot)
                }
                try await hook?(nextCount)
            }
            if LiveLook.writableCodes.contains(propID), !FujiProp.slotBlock.contains(propID) {
                let shouldFail = state.withLock { $0.failOnLivePropWrite }
                if shouldFail {
                    throw CameraError.disconnected("unplugged during live apply")
                }
            }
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
                s.sendObject2Calls += 1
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
            let hook = state.withLock { $0.onDeleteObject }
            try await hook?()
            let shouldLose = state.withLock { s -> Bool in
                s.deleteObjectCalls += 1
                if s.loseDeleteReply {
                    return true
                }
                if let h = params.first, s.pendingRenderHandle == h {
                    s.pendingRenderHandle = nil
                }
                return false
            }
            if shouldLose {
                throw CameraError.disconnected("lost DeleteObject reply")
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
    private static let fastRawTiming = FujiRawConverter.Timing(
        pollInterval: .milliseconds(5),
        renderTimeout: .seconds(5),
        uploadTimeout: .seconds(5),
        downloadTimeout: .seconds(5),
        commandTimeout: .seconds(5)
    )

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KomaUSBSlotTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeStudio(
        dir: URL,
        transport: FakeUSBPTPTransport,
        rendersDirectory: URL? = nil
    ) -> CameraStudioService {
        let suite = "KomaUSBSlotTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(false, forKey: "koma.recipes.icloudSyncEnabled")
        return CameraStudioService(
            recipeDirectory: dir.appendingPathComponent("Recipes", isDirectory: true),
            backupsDirectory: dir.appendingPathComponent("Backups", isDirectory: true),
            rendersDirectory: rendersDirectory ?? dir.appendingPathComponent("Renders", isDirectory: true),
            defaults: defaults,
            cloudSyncFactory: { _ in NoopRecipeCloudSync() },
            usbTransportFactory: { transport },
            slotTiming: .immediate,
            rawTiming: Self.fastRawTiming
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
        #expect(CameraStudioService.describeError(SharedCameraSessionError.identityChanged) == SharedCameraSessionError.identityChanged.errorDescription)
    }

    @Test func xe5VerifiedFirmwareWritesAndRestoresSlotCleanly() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X-E5", firmware: "1.12", serial: "XE5-12345")
        let studio = makeStudio(dir: dir, transport: transport)

        studio.connectUSBRecipes()
        let connected = await waitUntil { studio.isUSBConnected && !studio.isUSBBusy }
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
        #expect(transport.openCalls == 1)

        await studio.disconnectUSBRecipes()
    }

    @Test func x100viAppliesAndUndoesLiveLookWhileXE5ReportsReadableLiveGate() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let x100viTransport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "X100VI-LIVE")
        let x100viStudio = makeStudio(dir: dir.appendingPathComponent("x100vi"), transport: x100viTransport)

        x100viStudio.connectUSBRecipes()
        let x100viConnected = await waitUntil { x100viStudio.isUSBConnected && !x100viStudio.isUSBBusy }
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

        // FujiKit gates live C0 looks to X100VI; X-E5 surfaces a readable error in pre-flight without killing the session.
        let xe5Transport = FakeUSBPTPTransport(model: "X-E5", firmware: "1.12", serial: "XE5-LIVE")
        let xe5Studio = makeStudio(dir: dir.appendingPathComponent("xe5"), transport: xe5Transport)
        xe5Studio.connectUSBRecipes()
        let xe5Connected = await waitUntil { xe5Studio.isUSBConnected && !xe5Studio.isUSBBusy }
        #expect(xe5Connected)

        xe5Studio.applyLiveLook(recipe)
        let xe5Finished = await waitUntil { !xe5Studio.isWorkingOnSlots }
        #expect(xe5Finished)
        let liveError = try #require(xe5Studio.slotError)
        #expect(liveError.contains("X-E5"))
        #expect(!liveError.contains("CameraError error 4"))
        #expect(xe5Studio.isUSBConnected)
        await xe5Studio.disconnectUSBRecipes()
    }

    @Test func unverifiedFirmwareShowsReadableErrorWithoutRedundantReadAll() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X-E5", firmware: "1.20", serial: "XE5-UNVERIFIED")
        let studio = makeStudio(dir: dir, transport: transport)

        studio.connectUSBRecipes()
        let connected = await waitUntil { studio.isUSBConnected && !studio.isUSBBusy }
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
        // Pre-flight rejection keeps the live SharedCameraSession intact.
        #expect(studio.isUSBConnected)

        await studio.disconnectUSBRecipes()
    }

    @Test func slotModifiedBeforeWriteAbortsWithReadableMessage() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X-E5", firmware: "1.12", serial: "XE5-DRIFT")
        let studio = makeStudio(dir: dir, transport: transport)

        studio.connectUSBRecipes()
        let connected = await waitUntil { studio.isUSBConnected && !studio.isUSBBusy }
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
        // Session retired cleanly instead of leaving a zombie Connected badge.
        #expect(!studio.isUSBConnected)

        await studio.disconnectUSBRecipes()
    }

    @Test func recipesConnectionIsReusedByRawLabOverSingleSharedCameraSession() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "X100VI-SHARED")
        let studio = makeStudio(dir: dir, transport: transport)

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

        // Select and render a .RAF using the already-open SharedCameraSession.
        let rafURL = dir.appendingPathComponent("DSCF0001.RAF")
        try FakeRawConvCamera.tinyRAF(model: "X100VI").write(to: rafURL)
        studio.selectRAF(url: rafURL, securityScoped: false)
        let selected = await waitUntil { studio.selectedRAF?.url == rafURL && !studio.isInspectingSelectedRAF }
        #expect(selected)
        #expect(studio.selectedRAF?.cameraModel == "X100VI")
        #expect(studio.selectedRAF?.isValidRAF == true)

        let recipe = Recipe(name: "Classic Cuban", filmSim: .classicNeg, dynamicRange: .dr100)
        studio.renderSelectedRAF(recipe: recipe, exposureEV: 0, fullResolution: false, saveToPhotos: false)
        let rendered = await waitUntil { !studio.renderedOutputs.isEmpty && !studio.isUSBBusy }
        #expect(rendered)
        #expect(studio.rawConvError == nil)
        #expect(transport.openCalls == 1)
        #expect(transport.sendObject2Calls == 1)
        #expect(transport.deleteObjectCalls == 1)

        // Disconnecting from RAW Lab closes the single SharedCameraSession and clears both workspaces,
        // while keeping offline-first selectedRAF and renderedOutputs intact.
        await studio.disconnectRawConverter()
        #expect(transport.closeCalls == 1)
        #expect(!studio.isUSBConnected)
        #expect(studio.rawConvCameraInfo == nil)
        #expect(studio.cameraSlots.isEmpty)
        #expect(studio.selectedRAF?.url == rafURL)
        #expect(studio.renderedOutputs.count == 1)
    }

    @Test func rawLabConnectionIsReusedByRecipesOverSingleSharedCameraSession() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X-E5", firmware: "1.12", serial: "XE5-SHARED")
        let studio = makeStudio(dir: dir, transport: transport)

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

    @Test func offlineRAFSelectionParsesRAFHeaderAndPreFlightDetectsModelMismatch() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "X100VI-MISMATCH")
        let studio = makeStudio(dir: dir, transport: transport)

        // 1. Offline selection before connecting USB.
        let xt5RAF = dir.appendingPathComponent("XT5_SHOT.RAF")
        try FakeRawConvCamera.tinyRAF(model: "X-T5", size: 8192).write(to: xt5RAF)
        studio.selectRAF(url: xt5RAF, securityScoped: false)
        let parsed = await waitUntil { studio.selectedRAF?.url == xt5RAF && !studio.isInspectingSelectedRAF }
        #expect(parsed)
        #expect(studio.selectedRAF?.cameraModel == "X-T5")
        #expect(studio.selectedRAF?.isValidRAF == true)
        #expect(studio.selectedRAF?.fileSize == 8192)
        #expect(studio.selectedRAFModelMismatch == nil)

        // 2. Non-RAF file is flagged invalid locally.
        let badFile = dir.appendingPathComponent("NOT_A_RAF.RAF")
        try Data("not a fujifilm raw file".utf8).write(to: badFile)
        studio.selectRAF(url: badFile, securityScoped: false)
        let parsedBad = await waitUntil { studio.selectedRAF?.url == badFile && !studio.isInspectingSelectedRAF }
        #expect(parsedBad)
        #expect(studio.selectedRAF?.isValidRAF == false)
        #expect(studio.selectedRAF?.cameraModel == nil)

        // 3. Re-select X-T5 RAF and connect X100VI: pre-flight flags model mismatch and blocks upload
        // without retiring the live SharedCameraSession.
        studio.selectRAF(url: xt5RAF, securityScoped: false)
        let reselected = await waitUntil { studio.selectedRAF?.url == xt5RAF && !studio.isInspectingSelectedRAF }
        #expect(reselected)

        studio.connectRawConverter()
        let connected = await waitUntil { studio.rawConvCameraInfo != nil && !studio.isUSBBusy }
        #expect(connected)

        let mismatch = try #require(studio.selectedRAFModelMismatch)
        #expect(mismatch.rafModel == "X-T5")
        #expect(mismatch.cameraModel == "X100VI")

        let recipe = Recipe(name: "Street Chrome", filmSim: .classicChrome, dynamicRange: .dr100)
        studio.renderSelectedRAF(recipe: recipe, exposureEV: 0, fullResolution: false, saveToPhotos: false)
        #expect(studio.rawConvError?.contains("X-T5") == true)
        #expect(studio.rawConvError?.contains("X100VI") == true)
        #expect(transport.sendObject2Calls == 0)
        #expect(studio.isUSBConnected)
        #expect(studio.rawConvCameraInfo != nil)

        await studio.disconnectRawConverter()
    }

    @Test func singleUploadMultiRecipeBatchRendersSequentiallyAndPersistsViaBeforeCleanup() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "X100VI-BATCH")
        let studio = makeStudio(dir: dir, transport: transport)

        let rafURL = dir.appendingPathComponent("BRACKET.RAF")
        try FakeRawConvCamera.tinyRAF(model: "X100VI").write(to: rafURL)
        studio.selectRAF(url: rafURL, securityScoped: false)
        let selected = await waitUntil { studio.selectedRAF?.url == rafURL && !studio.isInspectingSelectedRAF }
        #expect(selected)

        studio.connectRawConverter()
        let connected = await waitUntil { studio.rawConvCameraInfo != nil && !studio.isUSBBusy }
        #expect(connected)

        let batch = [
            Recipe(name: "Street Chrome", filmSim: .classicChrome, dynamicRange: .dr100),
            Recipe(name: "Classic Cuban", filmSim: .classicNeg, dynamicRange: .dr100),
            Recipe(name: "Acros Street", filmSim: .acrosR, dynamicRange: .dr100),
        ]

        studio.renderSelectedRAF(recipes: batch, exposureEV: 2.0 / 3.0, fullResolution: true, saveToPhotos: false)
        let finished = await waitUntil { studio.renderedOutputs.count == 3 && !studio.isUSBBusy }
        #expect(finished)
        #expect(studio.rawConvError == nil)
        #expect(transport.openCalls == 1)
        #expect(transport.sendObject2Calls == 1)
        #expect(transport.startConversionCalls == 3)
        #expect(transport.deleteObjectCalls == 3)
        #expect(studio.isUSBConnected)
        #expect(studio.rawConvCameraInfo != nil)

        let uniqueURLs = Set(studio.renderedOutputs.map(\.fileURL))
        #expect(uniqueURLs.count == 3)
        for output in studio.renderedOutputs {
            #expect(FileManager.default.fileExists(atPath: output.fileURL.path))
            #expect(output.previewImage != nil)
            #expect(output.thumbnailImage != nil)
            #expect(output.byteCount > 0)
            #expect(output.fullResolution == true)
            #expect(abs(output.exposureEV - (2.0 / 3.0)) < 0.001)
            #expect(output.sourceRAFURL == rafURL)
            #expect(output.cleanupUnconfirmed == false)
        }

        await studio.disconnectRawConverter()
    }

    @Test func beforeCleanupFailureLeavesCameraObjectIntactAndRetiresSession() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Put a regular file where rendersDirectory expects a folder so beforeCleanup fails I/O.
        let blockedRendersPath = dir.appendingPathComponent("RendersBlocked")
        try Data("not a directory".utf8).write(to: blockedRendersPath)

        let transport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "X100VI-CLEANUP-FAIL")
        let studio = makeStudio(dir: dir, transport: transport, rendersDirectory: blockedRendersPath)

        let rafURL = dir.appendingPathComponent("DSCF0002.RAF")
        try FakeRawConvCamera.tinyRAF(model: "X100VI").write(to: rafURL)
        studio.selectRAF(url: rafURL, securityScoped: false)
        #expect(await waitUntil { studio.selectedRAF?.url == rafURL && !studio.isInspectingSelectedRAF })

        studio.connectRawConverter()
        #expect(await waitUntil { studio.rawConvCameraInfo != nil && !studio.isUSBBusy })

        let recipe = Recipe(name: "Classic Cuban", filmSim: .classicNeg, dynamicRange: .dr100)
        studio.renderSelectedRAF(recipe: recipe, exposureEV: 0, fullResolution: false, saveToPhotos: false)
        let settled = await waitUntil { studio.rawConvError != nil && !studio.isUSBBusy }
        #expect(settled)
        #expect(transport.sendObject2Calls == 1)
        #expect(transport.deleteObjectCalls == 0)
        #expect(studio.renderedOutputs.isEmpty)
        #expect(!studio.isUSBConnected)
        #expect(studio.rawConvCameraInfo == nil)
    }

    @Test func cancelMidBatchPreservesEarlierCompletedRenders() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "X100VI-CANCEL-BATCH")
        let secondStarted = Mutex(false)
        transport.setOnStartConversion { call in
            if call == 2 {
                secondStarted.withLock { $0 = true }
                try await Task.sleep(for: .seconds(10))
            }
        }

        let studio = makeStudio(dir: dir, transport: transport)
        let rafURL = dir.appendingPathComponent("MIDCANCEL.RAF")
        try FakeRawConvCamera.tinyRAF(model: "X100VI").write(to: rafURL)
        studio.selectRAF(url: rafURL, securityScoped: false)
        #expect(await waitUntil { studio.selectedRAF?.url == rafURL && !studio.isInspectingSelectedRAF })

        studio.connectRawConverter()
        #expect(await waitUntil { studio.rawConvCameraInfo != nil && !studio.isUSBBusy })

        let batch = [
            Recipe(name: "First Look", filmSim: .classicChrome, dynamicRange: .dr100),
            Recipe(name: "Second Look", filmSim: .classicNeg, dynamicRange: .dr100),
            Recipe(name: "Third Look", filmSim: .acrosR, dynamicRange: .dr100),
        ]
        studio.renderSelectedRAF(recipes: batch, exposureEV: 0, fullResolution: false, saveToPhotos: false)

        let reachedSecond = await waitUntil {
            secondStarted.withLock { $0 } && studio.renderedOutputs.count == 1
        }
        #expect(reachedSecond)

        studio.cancelRawRender()
        let settled = await waitUntil { !studio.isRenderingRaw && !studio.isUSBBusy }
        #expect(settled)
        #expect(studio.renderedOutputs.count == 1)
        #expect(studio.renderedOutputs.first?.recipeName == "First Look")
        if let savedURL = studio.renderedOutputs.first?.fileURL {
            #expect(FileManager.default.fileExists(atPath: savedURL.path))
        }
        #expect(studio.rawConvError == nil)
        #expect(!studio.isUSBConnected)
        #expect(studio.rawConvCameraInfo == nil)
    }

    @Test func cleanupUnconfirmedPreservesSavedOutputAndResetsConnectionStateCleanly() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "X100VI-LOST-DEL")
        transport.setLoseDeleteReply(true)
        let studio = makeStudio(dir: dir, transport: transport)

        let rafURL = dir.appendingPathComponent("LOSTDEL.RAF")
        try FakeRawConvCamera.tinyRAF(model: "X100VI").write(to: rafURL)
        studio.selectRAF(url: rafURL, securityScoped: false)
        #expect(await waitUntil { studio.selectedRAF?.url == rafURL && !studio.isInspectingSelectedRAF })

        studio.connectRawConverter()
        #expect(await waitUntil { studio.rawConvCameraInfo != nil && !studio.isUSBBusy })

        let batch = [
            Recipe(name: "Saved Look", filmSim: .classicChrome, dynamicRange: .dr100),
            Recipe(name: "Skipped Look", filmSim: .classicNeg, dynamicRange: .dr100),
        ]
        studio.renderSelectedRAF(recipes: batch, exposureEV: 0, fullResolution: false, saveToPhotos: false)

        let settled = await waitUntil { !studio.isRenderingRaw && !studio.isUSBBusy && studio.rawConvNotice != nil }
        #expect(settled)
        #expect(studio.renderedOutputs.count == 1)
        #expect(studio.renderedOutputs.first?.recipeName == "Saved Look")
        #expect(studio.renderedOutputs.first?.cleanupUnconfirmed == true)
        if let savedURL = studio.renderedOutputs.first?.fileURL {
            #expect(FileManager.default.fileExists(atPath: savedURL.path))
        }
        // Non-alarming notice, no red error, and retired session cleared cleanly for one-tap Reconnect.
        #expect(studio.rawConvError == nil)
        #expect(studio.rawConvNotice?.contains("Reconnect") == true)
        #expect(!studio.isUSBConnected)
        #expect(studio.rawConvCameraInfo == nil)
        #expect(studio.selectedRAF?.url == rafURL)
    }

    @Test func identityChangedRetiresSessionAndResetsConnectionState() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "SN-BODY-A")
        let studio = makeStudio(dir: dir, transport: transport)

        studio.connectUSBRecipes()
        #expect(await waitUntil { studio.isUSBConnected && studio.rawConvCameraInfo != nil && !studio.isUSBBusy })

        // Swap reported serial before next workflow; SharedCameraSession detects identityChanged and retires.
        transport.mutateSerial(to: "SN-BODY-B")
        let recipe = Recipe(name: "Street Chrome", filmSim: .classicChrome, dynamicRange: .dr100)
        studio.apply(SlotChange(operation: .write(recipe, 1)))

        let retired = await waitUntil { studio.slotError != nil && !studio.isUSBBusy }
        #expect(retired)
        #expect(studio.slotError == SharedCameraSessionError.identityChanged.errorDescription)
        #expect(!studio.isUSBConnected)
        #expect(studio.rawConvCameraInfo == nil)
        #expect(studio.cameraSlots.isEmpty)
    }

    @Test func sharedCameraSessionSerializesConcurrentWorkflows() async throws {
        let transport = FakeUSBPTPTransport(
            model: "X100VI",
            firmware: "1.32",
            transactDelay: .milliseconds(10)
        )
        let session = SharedCameraSession(
            transport: transport,
            searchTimeout: .seconds(5),
            slotTiming: .immediate,
            rawTiming: Self.fastRawTiming
        )

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                _ = try await session.withSlots { link in
                    try await link.readSlots()
                }
            }
            group.addTask {
                _ = try await session.withRAW { _, info in
                    info.model
                }
            }
            try await group.waitForAll()
        }

        #expect(transport.openCalls == 1)
        #expect(transport.maxConcurrentTransacts == 1)
        await session.close()
        #expect(transport.closeCalls == 1)
    }

    @Test func preCancelledUSBRequestReturnsWithoutSubmittingWork() async {
        var cancelled = false
        let task = Task { @MainActor in
            do {
                try await KomaUSBRequest<Void>.run(timeout: .seconds(5), timeoutError: CameraError.noCamera) { _ in
                    Issue.record("Cancelled USB request submitted work")
                }
            } catch is CancellationError {
                cancelled = true
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
        task.cancel()
        #expect(await waitUntil(timeout: .seconds(1)) { cancelled })
    }

    @Test(arguments: [false, true])
    func lateUSBOpenClosesAfterCancellationOrDeadline(timeout: Bool) async throws {
        let pending = Mutex<KomaUSBRequest<Void>?>(nil)
        let task = Task {
            try await KomaUSBRequest<Void>.run(
                timeout: timeout ? .milliseconds(20) : .seconds(5), timeoutError: CameraError.noCamera
            ) { request in
                pending.withLock { $0 = request }
            }
        }
        try #require(await waitUntil { pending.withLock { $0 != nil } })
        if timeout {
            await #expect(throws: CameraError.self) { try await task.value }
        } else {
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
        }
        let request = try #require(pending.withLock { $0 })
        var closed = false
        request.finishOpen { closed = true }
        #expect(closed)
    }

    @Test func successfulUSBOpenTransfersCloseOwnershipToCaller() async throws {
        let closed = Mutex(false)
        try await KomaUSBRequest<Void>.run(timeout: .seconds(1), timeoutError: CameraError.noCamera) { request in
            request.finishOpen { closed.withLock { $0 = true } }
        }
        #expect(!closed.withLock { $0 })
    }

    @Test func usbDeviceMatcherAcceptsFujifilmVendorAndZeroVendorNameFallback() {
        #expect(KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: PTP.fujifilmVendorID, name: nil))
        #expect(KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: PTP.fujifilmVendorID, name: "USB Camera"))

        #expect(!KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0x05AC, name: "FUJIFILM X-E5"))
        #expect(!KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0x054C, name: "Sony A7"))
        #expect(!KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0x04A9, name: "Canon EOS"))

        #expect(KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: "X-E5"))
        #expect(KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: "FUJIFILM X100VI"))
        #expect(KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: "X-T50"))
        #expect(KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: "GFX100RF"))
        #expect(KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: "GFX 50S II"))
        #expect(KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: "  x-pro3  "))
        #expect(KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: "X100VI-1234"))
        for name in ["Sony DSC-RX100M7", "RX100", "LUMIX-S5", "X-T", "FUJITSU", "My X-E5"] {
            #expect(!KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: name))
        }

        #expect(!KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: "Daniel's iPhone"))
        #expect(!KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: "iPad Pro"))
        #expect(!KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: "Canon EOS R5"))
        #expect(!KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: nil))
        #expect(!KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: 0, name: "   "))
    }

    private struct PendingDownload: Sendable {
        let directory: URL
        let finish: KomaUSBDownload.Completion
    }

    @Test(arguments: [false, true])
    func abandonedUSBDownloadCannotOverwriteRetry(timeout: Bool) async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let destination = dir.appendingPathComponent("frame.RAF")
        let queue = DispatchQueue(label: "USBDownloadTests")
        let pending = Mutex<PendingDownload?>(nil)
        let token = Progress(totalUnitCount: 1)
        let first = Task {
            try await KomaUSBDownload.run(
                to: destination, queue: queue, timeout: timeout ? .milliseconds(150) : .seconds(5),
                name: "frame.RAF"
            ) { directory, completion in
                pending.withLock { $0 = PendingDownload(directory: directory, finish: completion) }
                return token
            }
        }
        try #require(await waitUntil { pending.withLock { $0 != nil } })
        if timeout {
            await #expect(throws: ImportError.self) { try await first.value }
        } else {
            first.cancel()
            await #expect(throws: CancellationError.self) { try await first.value }
        }
        #expect(await waitUntil { token.isCancelled })
        let abandoned = try #require(pending.withLock { $0 })
        let replacement = Data([1, 2, 3])
        let count = try await KomaUSBDownload.run(
            to: destination, queue: queue, timeout: .seconds(1), name: "frame.RAF"
        ) { newDir, completion in
            #expect(newDir != abandoned.directory)
            do {
                try replacement.write(to: newDir.appendingPathComponent("frame.RAF"))
                completion(nil, nil)
            } catch {
                completion(nil, error)
            }
            return nil
        }
        #expect(count == replacement.count)
        try Data([0]).write(to: abandoned.directory.appendingPathComponent("frame.RAF"))
        abandoned.finish("frame.RAF", nil)
        #expect(try Data(contentsOf: destination) == replacement)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["frame.RAF"])
    }

    @Test func usbAuthorizationPolicyDefersNotDeterminedAndRejectsDenied() {
        #expect(KomaUSBAuthorizationPolicy.preBrowseDecision(contents: .authorized, control: .authorized) == .proceed)
        #expect(KomaUSBAuthorizationPolicy.preBrowseDecision(contents: .authorized, control: nil) == .proceed)
        #expect(KomaUSBAuthorizationPolicy.preBrowseDecision(contents: .notDetermined, control: .notDetermined) == .deferUntilDeviceFound)
        #expect(KomaUSBAuthorizationPolicy.preBrowseDecision(contents: .authorized, control: .notDetermined) == .deferUntilDeviceFound)
        #expect(KomaUSBAuthorizationPolicy.preBrowseDecision(contents: .timedOut, control: .notDetermined) == .deferUntilDeviceFound)
        #expect(KomaUSBAuthorizationPolicy.preBrowseDecision(contents: .denied, control: .authorized) == .failDenied)
        #expect(KomaUSBAuthorizationPolicy.preBrowseDecision(contents: .authorized, control: .denied) == .failDenied)
        #expect(KomaUSBAuthorizationPolicy.preBrowseDecision(contents: .restricted, control: nil) == .failDenied)

        #expect(KomaUSBAuthorizationPolicy.preSessionDecision(contents: .authorized, control: .authorized, requireControl: true) == .proceed)
        #expect(KomaUSBAuthorizationPolicy.preSessionDecision(contents: .notDetermined, control: .notDetermined, requireControl: true) == .proceed)
        #expect(KomaUSBAuthorizationPolicy.preSessionDecision(contents: .denied, control: .authorized, requireControl: true) == .failDenied)
        #expect(KomaUSBAuthorizationPolicy.preSessionDecision(contents: .authorized, control: .denied, requireControl: true) == .failDenied)
        #expect(KomaUSBAuthorizationPolicy.preSessionDecision(contents: .authorized, control: .denied, requireControl: false) == .proceed)
    }

    @Test(arguments: [false, true])
    func unexpectedUSBDisconnectClearsStudioStateImmediatelyAndIgnoresStaleTransport(duringWrite: Bool) async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let firstTransport = FakeUSBPTPTransport(model: "X-E5", firmware: "1.12", serial: "XE5-UNPLUG")
        let secondTransport = FakeUSBPTPTransport(model: "X-E5", firmware: "1.12", serial: "XE5-RECONNECT")
        let transports = Mutex<[FakeUSBPTPTransport]>([firstTransport, secondTransport])

        let suite = "KomaUSBDisconnectTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(false, forKey: "koma.recipes.icloudSyncEnabled")
        let studio = CameraStudioService(
            recipeDirectory: dir.appendingPathComponent("Recipes", isDirectory: true),
            backupsDirectory: dir.appendingPathComponent("Backups", isDirectory: true),
            rendersDirectory: dir.appendingPathComponent("Renders", isDirectory: true),
            defaults: defaults,
            cloudSyncFactory: { _ in NoopRecipeCloudSync() },
            usbTransportFactory: {
                transports.withLock { list in
                    list.isEmpty ? secondTransport : list.removeFirst()
                }
            },
            slotTiming: .immediate,
            rawTiming: Self.fastRawTiming
        )

        studio.connectUSBRecipes()
        let firstReady = await waitUntil { studio.isUSBConnected && studio.rawConvCameraInfo != nil && !studio.isUSBBusy }
        #expect(firstReady)
        #expect(studio.cameraSlots.count == 7)

        // Hold the old write until the user has requested a new connection.
        let pending = Mutex<CheckedContinuation<Void, Never>?>(nil)
        if duringWrite {
            firstTransport.interceptNextTransaction {
                await withCheckedContinuation { reply in pending.withLock { $0 = reply } }
                throw CameraError.disconnected("old camera")
            }
            studio.apply(SlotChange(operation: .write(Recipe(name: "Old", filmSim: .provia), 1)))
            try #require(await waitUntil { pending.withLock { $0 != nil } })
        }

        // Simulate physical USB unplug / power off reported by ImageCaptureCore.
        firstTransport.simulateUnexpectedDisconnect("Camera disconnected from USB-C.")
        let cleared = await waitUntil { !studio.isUSBConnected && studio.rawConvCameraInfo == nil && !studio.isUSBBusy }
        #expect(cleared)
        #expect(studio.cameraSlots.isEmpty)
        #expect(studio.usbCameraModel == nil)

        // Reconnect with a fresh transport; a late disconnect from the first transport must not affect it.
        studio.connectUSBRecipes()
        if duringWrite {
            pending.withLock { $0 }?.resume()
        }
        let secondReady = await waitUntil { studio.isUSBConnected && studio.rawConvCameraInfo != nil && !studio.isUSBBusy }
        #expect(secondReady)
        #expect(studio.slotError == nil)
        #expect(studio.lastSlotReports.isEmpty)
        #expect(studio.lastSlotBackupURL == nil)
        #expect(studio.slotNoticeEventID == nil)

        firstTransport.simulateUnexpectedDisconnect("late stale event")
        try? await Task.sleep(for: .milliseconds(50))
        #expect(studio.isUSBConnected)
        #expect(studio.rawConvCameraInfo != nil)
        #expect(studio.cameraSlots.count == 7)

        await studio.disconnectUSBRecipes()
    }

    @Test func cancellingPendingUSBConnectUnblocksCloseSessionWithoutDeadlock() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let slowTransport = FakeUSBPTPTransport(
            model: "X-E5",
            firmware: "1.12",
            serial: "XE5-CANCEL",
            openDelay: .seconds(10)
        )
        let studio = makeStudio(dir: dir, transport: slowTransport)

        studio.connectUSBRecipes()
        let started = await waitUntil { studio.isConnectingUSB && slowTransport.openCalls == 1 }
        #expect(started)

        // Cancelling mid-open must unwind promptly instead of blocking for the 10-second openDelay.
        let startedCancel = ContinuousClock.now
        studio.cancelUSBRecipeConnect()
        var closeCompleted = false
        let close = Task {
            await studio.closeAllSessions()
            closeCompleted = true
        }
        defer { close.cancel() }
        let settled = await waitUntil(timeout: .seconds(2)) {
            closeCompleted && !studio.isConnectingUSB && !studio.isUSBBusy && !studio.isUSBConnected
        }
        #expect(settled)
        #expect(ContinuousClock.now - startedCancel < .seconds(2))
    }

    @Test func lateCancelAsWithRAWFinishesPreservesRenderAndDetachesSessionCleanly() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "X100VI-LATE-CANCEL")
        let studio = makeStudio(dir: dir, transport: transport)

        let rafURL = dir.appendingPathComponent("LATECANCEL.RAF")
        try FakeRawConvCamera.tinyRAF(model: "X100VI").write(to: rafURL)
        studio.selectRAF(url: rafURL, securityScoped: false)
        #expect(await waitUntil { studio.selectedRAF?.url == rafURL && !studio.isInspectingSelectedRAF })

        studio.connectRawConverter()
        #expect(await waitUntil { studio.rawConvCameraInfo != nil && !studio.isUSBBusy })

        // Trigger cancel right inside DeleteObject (the final step of a 1-recipe render):
        // DeleteObject still returns OK so withRAW returns normally while Task.isCancelled is true,
        // causing SharedCameraSession to retire on exit.
        let deleteHit = Mutex(false)
        let releaseDelete = Mutex<CheckedContinuation<Void, Never>?>(nil)
        transport.setOnDeleteObject {
            deleteHit.withLock { $0 = true }
            await withCheckedContinuation { cont in
                releaseDelete.withLock { $0 = cont }
            }
        }

        let recipe = Recipe(name: "Late Save", filmSim: .classicChrome, dynamicRange: .dr100)
        studio.renderSelectedRAF(recipe: recipe, exposureEV: 0, fullResolution: false, saveToPhotos: false)
        #expect(await waitUntil { deleteHit.withLock { $0 } })

        studio.cancelRawRender()
        releaseDelete.withLock { $0 }?.resume()

        let settled = await waitUntil { !studio.isRenderingRaw && !studio.isUSBBusy }
        #expect(settled)
        #expect(studio.renderedOutputs.count == 1)
        #expect(studio.renderedOutputs.first?.recipeName == "Late Save")
        if let savedURL = studio.renderedOutputs.first?.fileURL {
            #expect(FileManager.default.fileExists(atPath: savedURL.path))
        }
        #expect(studio.rawConvError == nil)
        #expect(!studio.isUSBConnected)
        #expect(studio.rawConvCameraInfo == nil)
        #expect(await waitUntil { transport.closeCalls == 1 })
    }

    @Test func rawOnlyBodyWithoutSlotEditingKeepsRawLabConnectedAndRendersCleanly() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(
            model: "X-T3",
            firmware: "5.10",
            serial: "XT3-RAWONLY",
            supportsSlotEditing: false
        )
        let studio = makeStudio(dir: dir, transport: transport)

        let rafURL = dir.appendingPathComponent("XT3.RAF")
        try FakeRawConvCamera.tinyRAF(model: "X-T3").write(to: rafURL)
        studio.selectRAF(url: rafURL, securityScoped: false)
        #expect(await waitUntil { studio.selectedRAF?.url == rafURL && !studio.isInspectingSelectedRAF })

        studio.connectRawConverter()
        let ready = await waitUntil { studio.rawConvCameraInfo != nil && !studio.isUSBBusy }
        #expect(ready)
        #expect(studio.rawConvCameraInfo?.model == "X-T3")
        #expect(studio.rawConvError == nil)
        #expect(!studio.isUSBConnected)
        #expect(transport.openCalls == 1)
        #expect(transport.closeCalls == 0)

        let recipe = Recipe(name: "Classic Chrome", filmSim: .classicChrome, dynamicRange: .dr100)
        studio.renderSelectedRAF(recipe: recipe, exposureEV: 0, fullResolution: false, saveToPhotos: false)
        let rendered = await waitUntil { studio.renderedOutputs.count == 1 && !studio.isUSBBusy }
        #expect(rendered)
        #expect(studio.rawConvError == nil)
        #expect(transport.openCalls == 1)

        await studio.disconnectRawConverter()
        #expect(transport.closeCalls == 1)
    }

    @Test func rapidSelectRAFClearsStaleSelectionAndBlocksRenderWhileInspecting() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "X100VI-RAF-SWAP")
        let studio = makeStudio(dir: dir, transport: transport)
        studio.connectRawConverter()
        #expect(await waitUntil { studio.rawConvCameraInfo != nil && !studio.isUSBBusy })

        let rafA = dir.appendingPathComponent("SHOT_A.RAF")
        let rafB = dir.appendingPathComponent("SHOT_B.RAF")
        try FakeRawConvCamera.tinyRAF(model: "X100VI", size: 4096).write(to: rafA)
        try FakeRawConvCamera.tinyRAF(model: "X100VI", size: 8192).write(to: rafB)

        studio.selectRAF(url: rafA, securityScoped: false)
        #expect(await waitUntil { studio.selectedRAF?.url == rafA && !studio.isInspectingSelectedRAF })

        // Switch immediately to rafB: stale rafA must clear synchronously and block render until inspected.
        studio.selectRAF(url: rafB, securityScoped: false)
        #expect(studio.selectedRAF == nil)
        #expect(studio.isInspectingSelectedRAF == true)

        let recipe = Recipe(name: "Street Chrome", filmSim: .classicChrome, dynamicRange: .dr100)
        studio.renderSelectedRAF(recipe: recipe, exposureEV: 0, fullResolution: false, saveToPhotos: false)
        #expect(!studio.isRenderingRaw)
        #expect(studio.rawConvError == nil)
        #expect(transport.sendObject2Calls == 0)

        #expect(await waitUntil { studio.selectedRAF?.url == rafB && !studio.isInspectingSelectedRAF })
        #expect(studio.selectedRAF?.fileSize == 8192)

        studio.renderSelectedRAF(recipe: recipe, exposureEV: 0, fullResolution: false, saveToPhotos: false)
        #expect(await waitUntil { studio.renderedOutputs.count == 1 && !studio.isUSBBusy })
        #expect(studio.renderedOutputs.first?.sourceRAFURL == rafB)

        await studio.disconnectRawConverter()
    }

    @Test func trailingReadSlotsFailurePreservesLoadReportAndFailedLiveLookDoesNotLeakSnapshot() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Failing inside trailing readSlots() after link.load succeeds must still publish lastSlotReports.
        let slotTransport = FakeUSBPTPTransport(model: "X-E5", firmware: "1.12", serial: "XE5-RELOAD-FAIL")
        let slotStudio = makeStudio(dir: dir.appendingPathComponent("slotfail"), transport: slotTransport)
        slotStudio.connectUSBRecipes()
        #expect(await waitUntil { slotStudio.isUSBConnected && !slotStudio.isUSBBusy })

        let selectsBeforeApply = slotTransport.selectSlotCalls
        // link.load selects slot 1 once for snapshot and once for writeChecked (+2);
        // the 3rd selectSlot call is the start of trailing link.readSlots().
        slotTransport.setOnSelectSlot { callNumber in
            if callNumber == selectsBeforeApply + 3 {
                throw CameraError.disconnected("dropped during slot reload")
            }
        }

        let targetRecipe = Recipe(name: "Classic Cuban", filmSim: .classicNeg, dynamicRange: .dr100)
        slotStudio.apply(SlotChange(operation: .write(targetRecipe, 1)))
        let slotSettled = await waitUntil { !slotStudio.isWorkingOnSlots && slotStudio.slotError != nil }
        #expect(slotSettled)
        #expect(slotStudio.lastSlotReports.count == 1)
        #expect(slotStudio.lastSlotReports.first?.isConfirmed == true)
        #expect(slotStudio.lastSlotReportEventID != nil)
        #expect(slotStudio.slotError?.contains("Reconnect") == true)
        #expect(!slotStudio.isUSBConnected)

        // 2. applyLiveLook failing after onSnapshot must NOT leak lastLiveSnapshot onto a disconnected session.
        let liveTransport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "X100VI-LIVE-FAIL")
        let liveStudio = makeStudio(dir: dir.appendingPathComponent("livefail"), transport: liveTransport)
        liveStudio.connectUSBRecipes()
        #expect(await waitUntil { liveStudio.isUSBConnected && !liveStudio.isUSBBusy })

        liveTransport.setFailOnLivePropWrite(true)
        liveStudio.applyLiveLook(Recipe(name: "Acros Street", filmSim: .acrosR, dynamicRange: .dr100))
        let liveSettled = await waitUntil { !liveStudio.isWorkingOnSlots && liveStudio.slotError != nil }
        #expect(liveSettled)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(!liveStudio.isUSBConnected)
        #expect(liveStudio.lastLiveSnapshot == nil)
    }

    @Test func demoModeSupportsSlotWriteAndLiveLookUndo() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let transport = FakeUSBPTPTransport(model: "X100VI", firmware: "1.32", serial: "UNUSED")
        let studio = makeStudio(dir: dir, transport: transport)

        studio.connectDemoSlots()
        let connected = await waitUntil { studio.isUSBConnected && studio.isUsingDemoUSB && !studio.isUSBBusy }
        #expect(connected)
        #expect(transport.openCalls == 0)
        #expect(studio.cameraSlots.count == 7)

        let recipe = Recipe(name: "Demo Look", filmSim: .classicChrome, dynamicRange: .dr100)
        studio.apply(SlotChange(operation: .write(recipe, 1)))
        #expect(await waitUntil { !studio.isWorkingOnSlots && studio.lastSlotReports.first?.isConfirmed == true })
        #expect(studio.slotError == nil)

        studio.applyLiveLook(recipe)
        #expect(await waitUntil { !studio.isWorkingOnSlots && studio.lastLiveSnapshot != nil })
        #expect(studio.slotError == nil)

        studio.undoLiveLook()
        #expect(await waitUntil { !studio.isWorkingOnSlots && studio.lastLiveSnapshot == nil })
        #expect(studio.slotError == nil)

        await studio.disconnectUSBRecipes()
        #expect(!studio.isUSBConnected)
        #expect(!studio.isUsingDemoUSB)
    }
}
