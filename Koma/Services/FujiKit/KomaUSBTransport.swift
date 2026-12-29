//
//  KomaUSBTransport.swift
//  Koma
//
//  iOS & macOS ImageCaptureCore USB transport and card-reader photo source for Fujifilm cameras.
//
//  Addresses iOS-specific ImageCaptureCore behavior that differs from macOS:
//   1. Checks iOS external-camera contents/control authorization off the main actor on a
//      concurrent queue (Apple's ICPrefManager can block the calling thread with
//      dispatch_semaphore_wait), avoids invoking blocking request*Authorization calls
//      before ICDeviceBrowser discovers an attached camera, and refuses to call
//      requestOpenSession on a browser whose authorization call timed out.
//   2. Matches Fujifilm cameras by USB Vendor ID (0x04CB) AND falls back to Fujifilm
//      model-name matching when iOS reports usbVendorID == 0, while rejecting non-Fujifilm
//      vendors and Apple devices.
//   3. Runs PTP commands and session open/close calls off @MainActor on a dedicated
//      command queue, supports Swift Task cancellation across all async waits, stops
//      ICDeviceBrowser explicitly on close/disconnect, and notifies owners immediately
//      when ImageCaptureCore reports camera removal or session closure.
//   4. Emits lifecycle & error diagnostics (authorization states, discovered devices,
//      capabilities, NSError domain/code, non-OK PTP responses) to Koma's Activity Log
//      without flooding @MainActor with per-property OK traces.
//

#if canImport(ImageCaptureCore)
import Foundation
import FujiKit
@preconcurrency import ImageCaptureCore
import Synchronization

// MARK: - Disconnect Notification Protocol

nonisolated protocol USBDisconnectNotifying: AnyObject, Sendable {
    func setDisconnectHandler(_ handler: (@Sendable (String) -> Void)?)
}

// MARK: - Device Matching

nonisolated enum KomaUSBDeviceMatcher {
    private static let appleDeviceTokens = [
        "IPHONE", "IPAD", "IPOD",
    ]

    /// Returns true if an `ICDevice` represents a Fujifilm camera.
    ///
    /// When `vendorID` is populated (non-zero, standard on macOS and most iOS USB PTP sessions),
    /// it must strictly match Fujifilm's USB Vendor ID (`0x04CB`). When iOS reports `vendorID == 0`,
    /// falls back to Fujifilm model-name matching while explicitly excluding Apple devices.
    static func isFujifilmCamera(vendorID: Int, name: String?) -> Bool {
        if vendorID != 0 {
            return vendorID == PTP.fujifilmVendorID
        }
        guard let rawName = name?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty else {
            return false
        }
        let upper = rawName.uppercased()
        if appleDeviceTokens.contains(where: { upper.contains($0) }) {
            return false
        }
        // A zero VID is ambiguous. Only accept a leading brand or a complete
        // model designation, never a substring such as X100 in DSC-RX100.
        return upper.range(
            of: #"^(?:(?:FUJIFILM|FUJI|FINEPIX)\b|(?:X100[A-Z]*|X-(?:E|T|H|S|M|PRO|A)\d+[A-Z]*|GFX[ -]?\d+[A-Z]*)(?:$|[\s_-]))"#,
            options: .regularExpression
        ) != nil
    }
}

// MARK: - Authorization Policy (Testable across platforms)

nonisolated enum KomaUSBAuthState: String, Equatable, Sendable {
    case authorized
    case notDetermined
    case denied
    case restricted
    case timedOut
}

nonisolated enum KomaUSBAuthDecision: Equatable, Sendable {
    case proceed
    case deferUntilDeviceFound
    case failDenied
}

nonisolated enum KomaUSBAuthorizationPolicy {
    /// Decides whether browsing may start given pre-browse iOS authorization states.
    /// Denials/restrictions fail immediately; `.notDetermined` / `.timedOut` are deferred
    /// until a device attaches because iOS 18+ may withhold prompting before attachment.
    static func preBrowseDecision(
        contents: KomaUSBAuthState,
        control: KomaUSBAuthState?
    ) -> KomaUSBAuthDecision {
        if contents == .denied || contents == .restricted {
            return .failDenied
        }
        if let control, control == .denied || control == .restricted {
            return .failDenied
        }
        if contents == .authorized, (control == nil || control == .authorized) {
            return .proceed
        }
        return .deferUntilDeviceFound
    }

    /// Decides whether `requestOpenSession` may proceed once a camera has been discovered.
    /// Explicit `.denied` / `.restricted` fails; `.notDetermined` still lets `requestOpenSession`
    /// attempt the system prompt instead of blocking prematurely.
    static func preSessionDecision(
        contents: KomaUSBAuthState,
        control: KomaUSBAuthState?,
        requireControl: Bool
    ) -> KomaUSBAuthDecision {
        if contents == .denied || contents == .restricted {
            return .failDenied
        }
        if requireControl, let control, control == .denied || control == .restricted {
            return .failDenied
        }
        return .proceed
    }
}

// MARK: - Concurrency Helpers

private nonisolated final class KomaOnceFlag: Sendable {
    private let claimed = Mutex(false)

    func claim() -> Bool {
        claimed.withLock { flag in
            if flag { return false }
            flag = true
            return true
        }
    }
}

/// A single callback, deadline or cancellation takes ownership of the continuation.
/// Cancellation before registration is picked up by the check immediately after it.
nonisolated final class KomaUSBRequest<Value: Sendable>: Sendable {
    private let waiter = Mutex<CheckedContinuation<Value, any Error>?>(nil)

    @discardableResult
    func finish(_ result: Result<Value, any Error>) -> Bool {
        let continuation = waiter.withLock { current in
            defer { current = nil }
            return current
        }
        continuation?.resume(with: result)
        return continuation != nil
    }

    static func run(
        timeout: Duration,
        timeoutError: any Error,
        start: @Sendable (KomaUSBRequest<Value>) -> Void
    ) async throws -> Value {
        let request = KomaUSBRequest()
        return try await withTaskCancellationHandler {
            var timer: Task<Void, Never>?
            defer { timer?.cancel() }
            return try await withCheckedThrowingContinuation { continuation in
                request.waiter.withLock { $0 = continuation }
                guard !Task.isCancelled else {
                    request.finish(.failure(CancellationError()))
                    return
                }
                timer = Task.detached {
                    do { try await Task.sleep(for: timeout) } catch { return }
                    request.finish(.failure(timeoutError))
                }
                start(request)
            }
        } onCancel: {
            request.finish(.failure(CancellationError()))
        }
    }
}

extension KomaUSBRequest where Value == Void {
    /// ImageCaptureCore cannot cancel an open already submitted to the device.
    /// A successful late reply still owns a session and must balance it with a close.
    nonisolated func finishOpen(closeUnclaimed: () -> Void) {
        if !finish(.success(())) { closeUnclaimed() }
    }
}

/// Each attempt owns a private directory. ImageCaptureCore can still finish
/// after cancellation, even when the next import has the same staging URL.
nonisolated enum KomaUSBDownload {
    typealias Completion = @Sendable (String?, (any Error)?) -> Void

    static func run(
        to destination: URL, queue: DispatchQueue, timeout: Duration, name: String,
        start: @escaping @Sendable (URL, @escaping Completion) -> Progress?
    ) async throws -> Int {
        let fm = FileManager.default
        let directory = destination.deletingLastPathComponent()
            .appendingPathComponent(".usb-\(UUID().uuidString)", isDirectory: true)
        let progress = Mutex<Progress?>(nil)
        let saved: String
        do {
            saved = try await KomaUSBRequest<String>.run(
                timeout: timeout, timeoutError: ImportError.timeout("downloading \(name) over USB")
            ) { request in
                queue.async {
                    do {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    } catch {
                        request.finish(.failure(error))
                        return
                    }
                    let token = start(directory) { filename, error in
                        if let error {
                            try? FileManager.default.removeItem(at: directory)
                            request.finish(.failure(ImportError.incomplete("download of \(name) failed: \(error.localizedDescription)")))
                        } else if !request.finish(.success(filename ?? destination.lastPathComponent)) {
                            // The waiter timed out or was cancelled. Only this callback
                            // knows that the framework has finished writing.
                            try? FileManager.default.removeItem(at: directory)
                        }
                    }
                    progress.withLock { $0 = token }
                }
            }
        } catch {
            // Serialize with submission so cancellation during requestDownload
            // also reaches a Progress returned after the waiter has resumed.
            queue.async {
                let token = progress.withLock { $0 }
                token?.cancel()
            }
            throw error
        }
        defer { try? FileManager.default.removeItem(at: directory) }
        try Task.checkCancellation()
        guard !saved.isEmpty, saved != ".", saved != "..", !saved.contains("/") else {
            throw ImportError.invalid("Unexpected USB download filename")
        }
        let landed = directory.appendingPathComponent(saved)
        let attributes = try fm.attributesOfItem(atPath: landed.path)
        if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
        try fm.moveItem(at: landed, to: destination)
        return (attributes[.size] as? NSNumber)?.intValue ?? 0
    }
}

private nonisolated struct KomaUncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

@MainActor
private final class KomaAsyncSignal {
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

    func wait(timeout: Duration) async -> Bool {
        if Task.isCancelled { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                waiters[id] = cont
                Task { [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.resume(id, false)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resume(id, false) }
        }
    }

    func fireAll() {
        let pending = waiters.values
        waiters.removeAll()
        for cont in pending {
            cont.resume(returning: true)
        }
    }

    private func resume(_ id: UUID, _ value: Bool) {
        let cont = waiters.removeValue(forKey: id)
        cont?.resume(returning: value)
    }
}

private nonisolated enum KomaLittleEndian {
    static func u16(_ b: [UInt8], _ o: Int) -> UInt16 {
        UInt16(b[o]) | (UInt16(b[o + 1]) << 8)
    }

    static func u32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(b[o])
            | (UInt32(b[o + 1]) << 8)
            | (UInt32(b[o + 2]) << 16)
            | (UInt32(b[o + 3]) << 24)
    }
}

// MARK: - iOS Authorization Bridge (Off-Main-Thread, Concurrent, Cancellable)

#if os(iOS)
private nonisolated enum KomaICAuthorizationBridge {
    /// Concurrent queue so a blocked ICPrefManager semaphore on one query cannot starve
    /// another query or the main UI thread.
    private static let queue = DispatchQueue(
        label: "net.danielz.Koma.icAuth",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private static func map(_ status: ICAuthorizationStatus) -> KomaUSBAuthState {
        switch status {
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        default: return .notDetermined
        }
    }

    /// Reads the current authorization status without triggering a blocking system prompt.
    static func currentContentsStatus(
        browser: ICDeviceBrowser,
        timeout: Duration = .seconds(3)
    ) async -> KomaUSBAuthState {
        let box = KomaUncheckedBox(browser)
        return (try? await KomaUSBRequest<KomaUSBAuthState>.run(
            timeout: timeout, timeoutError: CameraError.timeout("checking USB contents authorization")
        ) { request in
            queue.async {
                request.finish(.success(map(box.value.contentsAuthorizationStatus)))
            }
        }) ?? .timedOut
    }

    /// Reads the current control authorization status without triggering a blocking system prompt.
    static func currentControlStatus(
        browser: ICDeviceBrowser,
        timeout: Duration = .seconds(3)
    ) async -> KomaUSBAuthState {
        let box = KomaUncheckedBox(browser)
        return (try? await KomaUSBRequest<KomaUSBAuthState>.run(
            timeout: timeout, timeoutError: CameraError.timeout("checking USB control authorization")
        ) { request in
            queue.async {
                request.finish(.success(map(box.value.controlAuthorizationStatus)))
            }
        }) ?? .timedOut
    }

    static func requestContents(
        browser: ICDeviceBrowser,
        timeout: Duration = .seconds(20)
    ) async -> KomaUSBAuthState {
        let box = KomaUncheckedBox(browser)
        return (try? await KomaUSBRequest<KomaUSBAuthState>.run(
            timeout: timeout, timeoutError: CameraError.timeout("checking USB contents authorization")
        ) { request in
            queue.async {
                let current = map(box.value.contentsAuthorizationStatus)
                if current == .notDetermined {
                    box.value.requestContentsAuthorization { @Sendable status in
                        request.finish(.success(map(status)))
                    }
                } else {
                    request.finish(.success(current))
                }
            }
        }) ?? .timedOut
    }

    static func requestControl(
        browser: ICDeviceBrowser,
        timeout: Duration = .seconds(20)
    ) async -> KomaUSBAuthState {
        let box = KomaUncheckedBox(browser)
        return (try? await KomaUSBRequest<KomaUSBAuthState>.run(
            timeout: timeout, timeoutError: CameraError.timeout("checking USB control authorization")
        ) { request in
            queue.async {
                let current = map(box.value.controlAuthorizationStatus)
                if current == .notDetermined {
                    box.value.requestControlAuthorization { @Sendable status in
                        request.finish(.success(map(status)))
                    }
                } else {
                    request.finish(.success(current))
                }
            }
        }) ?? .timedOut
    }
}
#endif

private nonisolated func openUSBSession(
    camera: KomaUncheckedBox<ICCameraDevice>,
    queue: DispatchQueue,
    timeoutError: any Error,
    failure: @escaping @Sendable (String) -> any Error
) async throws {
    try await KomaUSBRequest<Void>.run(timeout: .seconds(20), timeoutError: timeoutError) { request in
        queue.async {
            camera.value.requestOpenSession(options: [:]) { @Sendable error in
                if let error {
                    let ns = error as NSError
                    request.finish(.failure(failure(
                        "Couldn't open a USB session (\(ns.domain) \(ns.code)): \(error.localizedDescription)"
                    )))
                } else {
                    request.finishOpen {
                        queue.async { camera.value.requestCloseSession(options: [:]) { @Sendable _ in } }
                    }
                }
            }
        }
    }
}

// MARK: - 1. KomaImageCaptureTransport (USB RAW CONV. PTP Transport)

@MainActor
final class KomaImageCaptureTransport: PTPTransport, USBDisconnectNotifying {
    var catalogTimeout: Duration
    var commandTimeout: Duration
    var verbosePTPTrace: Bool
    var trace: (@Sendable (String) -> Void)? {
        get { callbacks.withLock { $0.trace } }
        set { callbacks.withLock { $0.trace = newValue } }
    }

    private(set) var cameraName: String?
    private(set) var usbProductID: Int?
    var hasCamera: Bool { camera != nil }

    private struct Callbacks {
        var trace: (@Sendable (String) -> Void)?
        var onDisconnect: (@Sendable (String) -> Void)?
    }

    private let callbacks = Mutex(Callbacks())
    /// Dedicated background queue for ImageCaptureCore session/PTP calls so XPC stalls never block UI.
    private let commandQueue = DispatchQueue(label: "net.danielz.Koma.usb.ptp", qos: .userInitiated)
    private let browser = ICDeviceBrowser()
    private var proxy: TransportDelegateProxy?
    // ICDevice.delegate is unretained. Detach on every path that drops the
    // device, including an unplug or a close while an open is still pending.
    private var camera: ICCameraDevice? {
        willSet { if camera !== newValue { camera?.delegate = nil } }
    }
    private var sessionOpen = false
    private var catalogReady = false
    private var started = false
    private var closingByClient = false
    private var notifiedDisconnect = false
    private let deviceSignal = KomaAsyncSignal()
    private let readySignal = KomaAsyncSignal()
    private var transactionID: UInt32 = 0
    private var ignoredDevices: [String] = []

    init(
        catalogTimeout: Duration = .seconds(15),
        commandTimeout: Duration = .seconds(10),
        verbosePTPTrace: Bool = false
    ) {
        self.catalogTimeout = catalogTimeout
        self.commandTimeout = commandTimeout
        self.verbosePTPTrace = verbosePTPTrace
    }

    nonisolated func setDisconnectHandler(_ handler: (@Sendable (String) -> Void)?) {
        callbacks.withLock { $0.onDisconnect = handler }
    }

    /// Detach unsafe-unretained delegates and stop ICDeviceBrowser on the main thread
    /// before releasing, avoiding EXC_BAD_ACCESS in -[ICCameraDeviceBrowser notifySuspension:].
    deinit {
        let cam = camera
        if !started, cam == nil { return }
        let box = KomaUncheckedBox((browser, cam, proxy))
        DispatchQueue.main.async {
            box.value.1?.delegate = nil
            box.value.0.delegate = nil
            box.value.0.stop()
            _ = box.value.2
        }
    }

    func startBrowsing() {
        guard !started else { return }
        started = true
        let p = TransportDelegateProxy(owner: self)
        proxy = p
        browser.delegate = p
        let mask = ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: mask) ?? .camera
        browser.start()
        emit("browsing for USB cameras (mask 0x\(String(browser.browsedDeviceTypeMask.rawValue, radix: 16)))")
        if let existing = browser.devices, !existing.isEmpty {
            emit("browser already lists \(existing.count) device(s)")
            for dev in existing {
                deviceAdded(dev)
            }
        }
    }

    private func stopBrowsing() {
        let cam = camera
        let p = proxy
        let wasStarted = started
        started = false
        cam?.delegate = nil
        browser.delegate = nil
        if wasStarted {
            browser.stop()
        }
        // Keep proxy alive across one main-queue turn in case ImageCaptureCore has a queued
        // suspension callback referencing the unretained delegate pointer.
        if let p {
            let box = KomaUncheckedBox(p)
            DispatchQueue.main.async { _ = box.value }
        }
        proxy = nil
    }

    // MARK: PTPTransport

    func open(timeout: Duration) async throws {
        try Task.checkCancellation()
        closingByClient = false
        notifiedDisconnect = false

        #if os(iOS)
        // Read current status non-blockingly before browsing (never trigger blocking ICPrefManager
        // prompts prior to ICDeviceBrowser.start(), which can deadlock the main thread on iOS).
        let preContents = await KomaICAuthorizationBridge.currentContentsStatus(browser: browser, timeout: .seconds(3))
        let preControl = await KomaICAuthorizationBridge.currentControlStatus(browser: browser, timeout: .seconds(3))
        try Task.checkCancellation()
        emit("iOS pre-browse auth: contents=\(preContents.rawValue), control=\(preControl.rawValue)")
        if KomaUSBAuthorizationPolicy.preBrowseDecision(contents: preContents, control: preControl) == .failDenied {
            throw CameraError.notAuthorized
        }
        #endif

        startBrowsing()

        if camera == nil, let existing = browser.devices {
            for dev in existing {
                deviceAdded(dev)
            }
        }
        if camera == nil {
            emit("waiting up to \(timeout) for a Fujifilm camera")
            _ = await deviceSignal.wait(timeout: timeout)
            try Task.checkCancellation()
        }
        guard let camera else {
            stopBrowsing()
            if !ignoredDevices.isEmpty {
                emit("timed out with no Fujifilm camera (ignored: \(ignoredDevices.joined(separator: ", ")))")
            }
            throw CameraError.noCamera
        }

        #if os(iOS)
        // Only invoke blocking authorization prompts after the physical camera is discovered,
        // and skip them completely when already authorized.
        if preContents != .authorized || preControl != .authorized {
            let postContents = preContents == .authorized
                ? .authorized
                : await KomaICAuthorizationBridge.requestContents(browser: browser, timeout: .seconds(20))
            try Task.checkCancellation()
            let postControl = preControl == .authorized
                ? .authorized
                : await KomaICAuthorizationBridge.requestControl(browser: browser, timeout: .seconds(20))
            try Task.checkCancellation()
            emit("iOS pre-session auth: contents=\(postContents.rawValue), control=\(postControl.rawValue)")
            if KomaUSBAuthorizationPolicy.preSessionDecision(
                contents: postContents,
                control: postControl,
                requireControl: true
            ) == .failDenied {
                stopBrowsing()
                throw CameraError.notAuthorized
            }
            // If iOS authorization timed out, ICPrefManager may still hold an internal lock on this
            // browser; fail cleanly instead of calling requestOpenSession into a wedged state.
            if postContents == .timedOut || postControl == .timedOut {
                stopBrowsing()
                throw CameraError.timeout("waiting for iOS external camera permission")
            }
        }
        #endif

        if !sessionOpen {
            let startedAt = ContinuousClock.now
            let camBox = KomaUncheckedBox(camera)
            let queue = commandQueue
            let caps = camera.capabilities.joined(separator: ", ")
            emit("opening USB session on \(camera.name ?? "camera") (caps: [\(caps)])")
            try await openUSBSession(
                camera: camBox, queue: queue,
                timeoutError: CameraError.timeout("opening the USB session"),
                failure: { CameraError.transport($0) }
            )
            guard self.camera === camera, !closingByClient else {
                queue.async { camBox.value.requestCloseSession(options: [:]) { @Sendable _ in } }
                throw CancellationError()
            }
            sessionOpen = true
            if Task.isCancelled {
                await close()
                throw CancellationError()
            }
            let postCaps = camera.capabilities.joined(separator: ", ")
            emit("session open on \(camera.name ?? "camera") in \(ContinuousClock.now - startedAt) (caps: [\(postCaps)])")
        }

        if !catalogReady {
            let ready = await readySignal.wait(timeout: catalogTimeout)
            if Task.isCancelled {
                await close()
                throw CancellationError()
            }
            emit(ready ? "catalog ready" : "catalog still loading after \(catalogTimeout); going ahead")
        }
    }

    func close() async {
        closingByClient = true
        let activeCamera = camera
        let wasOpen = sessionOpen
        sessionOpen = false
        catalogReady = false
        camera = nil
        cameraName = nil
        usbProductID = nil
        deviceSignal.fireAll()
        readySignal.fireAll()

        if let activeCamera, wasOpen {
            let camBox = KomaUncheckedBox(activeCamera)
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let once = KomaOnceFlag()
                commandQueue.async {
                    camBox.value.requestCloseSession(options: [:]) { @Sendable _ in
                        if once.claim() { cont.resume() }
                    }
                }
                Task.detached {
                    try? await Task.sleep(for: .seconds(5))
                    if once.claim() { cont.resume() }
                }
            }
            emit("session closed")
        }
        stopBrowsing()
    }

    func transact(_ operation: UInt16, params: [UInt32], dataOut: Data?, timeout: Duration?) async throws -> PTPResult {
        try Task.checkCancellation()
        guard let camera else { throw CameraError.disconnected("camera unplugged") }
        guard sessionOpen else { throw CameraError.disconnected("no open session") }
        transactionID &+= 1
        let command = PTPContainer.command(operation, transactionID: transactionID, params: params).pack()
        let limit = timeout ?? commandTimeout
        let opName = String(format: "0x%04X", operation)
        let camBox = KomaUncheckedBox(camera)
        let queue = commandQueue

        let (data, response): (Data, Data) = try await Self.sendPTPCommand(
            camera: camBox,
            command: command,
            dataOut: dataOut,
            opName: opName,
            timeout: limit,
            queue: queue
        )

        let r = [UInt8](response)
        let result: PTPResult
        if r.count >= 8 {
            var rp: [UInt32] = []
            var off = PTPContainer.headerSize
            while off + 4 <= r.count && rp.count < 5 {
                rp.append(KomaLittleEndian.u32(r, off))
                off += 4
            }
            result = PTPResult(code: KomaLittleEndian.u16(r, 6), params: rp, data: data)
        } else {
            result = PTPResult(code: PTP.Response.ok, data: data, responseMissing: true)
        }

        if verbosePTPTrace || !result.isOK {
            let p = params.map { String(format: "%X", $0) }.joined(separator: ",")
            emit(
                "PTP \(opName)(\(p))"
                    + (dataOut.map { " out \($0.count)B \($0.prefix(24).hexString)" } ?? "")
                    + " → \(PTP.Response.name(result.code))"
                    + (data.isEmpty ? "" : " in \(data.count)B \(data.prefix(24).hexString)")
            )
        }
        return result
    }

    private nonisolated static func sendPTPCommand(
        camera: KomaUncheckedBox<ICCameraDevice>,
        command: Data,
        dataOut: Data?,
        opName: String,
        timeout: Duration,
        queue: DispatchQueue
    ) async throws -> (Data, Data) {
        return try await KomaUSBRequest<(Data, Data)>.run(
            timeout: timeout, timeoutError: CameraError.timeout("PTP \(opName) after \(timeout)")
        ) { request in
            queue.async {
                camera.value.requestSendPTPCommand(command, outData: dataOut) { @Sendable (data: Data, response: Data, error: (any Error)?) in
                    if let error {
                        let ns = error as NSError
                        request.finish(.failure(CameraError.transport(
                            "PTP \(opName) failed (\(ns.domain) \(ns.code)): \(error.localizedDescription)"
                        )))
                    } else {
                        request.finish(.success((data, response)))
                    }
                }
            }
        }
    }

    // MARK: Delegate Events

    fileprivate func deviceAdded(_ device: ICDevice) {
        guard started, !closingByClient, camera == nil, let found = device as? ICCameraDevice else { return }
        let name = found.name ?? "?"
        let vid = Int(found.usbVendorID)
        let pid = Int(found.usbProductID)
        let transport = found.transportType ?? "?"
        guard KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: vid, name: found.name) else {
            let desc = "\(name) (VID 0x\(String(vid, radix: 16)), PID 0x\(String(pid, radix: 16)), \(transport))"
            ignoredDevices.append(desc)
            emit("ignoring non-Fujifilm device \(desc)")
            return
        }
        camera = found
        cameraName = found.name
        usbProductID = pid
        found.delegate = proxy
        emit("found \(name) (VID 0x\(String(vid, radix: 16)), PID 0x\(String(pid, radix: 16)), transport \(transport))")
        deviceSignal.fireAll()
    }

    fileprivate func deviceRemoved(_ device: ICDevice) {
        guard let camera, device == camera else { return }
        emit("camera removed")
        self.camera = nil
        cameraName = nil
        usbProductID = nil
        sessionOpen = false
        catalogReady = false
        deviceSignal.fireAll()
        readySignal.fireAll()
        stopBrowsing()
        notifyUnexpectedDisconnect("Camera disconnected from USB-C.")
    }

    fileprivate func sessionClosed(_ device: ICDevice, _ error: (any Error)?) {
        guard let camera, device == camera else { return }
        let detail = error.map { " (\($0.localizedDescription))" } ?? ""
        emit("session closed by ImageCaptureCore\(detail)")
        sessionOpen = false
        catalogReady = false
        readySignal.fireAll()
        if !closingByClient {
            self.camera = nil
            cameraName = nil
            usbProductID = nil
            stopBrowsing()
            notifyUnexpectedDisconnect("USB-C session closed\(detail).")
        }
    }

    fileprivate func catalogComplete(_ device: ICDevice) {
        guard let camera, device == camera else { return }
        catalogReady = true
        readySignal.fireAll()
    }

    fileprivate func noteLifecycle(_ message: String) {
        emit(message)
    }

    private func notifyUnexpectedDisconnect(_ reason: String) {
        guard !closingByClient, !notifiedDisconnect else { return }
        notifiedDisconnect = true
        let handler = callbacks.withLock { $0.onDisconnect }
        handler?(reason)
    }

    private func emit(_ line: String) {
        let sink = callbacks.withLock { $0.trace }
        sink?("usb: " + line)
    }
}

private nonisolated final class TransportDelegateProxy: NSObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate, @unchecked Sendable {
    weak var owner: KomaImageCaptureTransport?

    init(owner: KomaImageCaptureTransport) {
        self.owner = owner
    }

    private func hop(_ device: ICDevice, _ body: @escaping @MainActor (KomaImageCaptureTransport, ICDevice) -> Void) {
        let box = KomaUncheckedBox(device)
        let owner = owner
        Task { @MainActor in
            guard let owner else { return }
            body(owner, box.value)
        }
    }

    private func hopNote(_ message: String) {
        let owner = owner
        Task { @MainActor in
            owner?.noteLifecycle(message)
        }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        hop(device) { $0.deviceAdded($1) }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        hop(device) { $0.deviceRemoved($1) }
    }

    #if os(iOS)
    func deviceBrowserWillSuspendOperations(_ browser: ICDeviceBrowser) {
        hopNote("ImageCaptureCore will suspend operations (app backgrounding)")
    }

    func deviceBrowserDidSuspendOperations(_ browser: ICDeviceBrowser) {
        hopNote("ImageCaptureCore suspended operations")
    }

    func deviceBrowserDidCancelSuspendOperations(_ browser: ICDeviceBrowser) {
        hopNote("ImageCaptureCore cancelled operation suspension")
    }

    func deviceBrowserDidResumeOperations(_ browser: ICDeviceBrowser) {
        hopNote("ImageCaptureCore resumed operations")
    }
    #endif

    func didRemove(_ device: ICDevice) {
        hop(device) { $0.deviceRemoved($1) }
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {}

    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        let boxed = error.map { KomaUncheckedBox($0 as any Error) }
        hop(device) { owner, dev in owner.sessionClosed(dev, boxed?.value) }
    }

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        hop(device) { $0.catalogComplete($1) }
    }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}

// MARK: - 2. KomaUSBPhotoSource (USB CARD READER Photo Import)

@MainActor
final class KomaUSBPhotoSource: PhotoSource, USBDisconnectNotifying {
    nonisolated let route = ImportRoute.usb
    var deviceTimeout: Duration
    var catalogTimeout: Duration
    var trace: (@Sendable (String) -> Void)? {
        get { callbacks.withLock { $0.trace } }
        set { callbacks.withLock { $0.trace = newValue } }
    }
    private(set) var cameraName: String?
    var catalogComplete: Bool { catalogReady }

    private struct Callbacks {
        var trace: (@Sendable (String) -> Void)?
        var onDisconnect: (@Sendable (String) -> Void)?
    }

    private let callbacks = Mutex(Callbacks())
    private let commandQueue = DispatchQueue(label: "net.danielz.Koma.usb.card", qos: .userInitiated)
    private let browser = ICDeviceBrowser()
    private var proxy: PhotoSourceDelegateProxy?
    private var camera: ICCameraDevice? {
        willSet { if camera !== newValue { camera?.delegate = nil } }
    }
    private var files: [String: ICCameraFile] = [:]
    private var started = false
    private var sessionOpen = false
    private var catalogReady = false
    private var closingByClient = false
    private var notifiedDisconnect = false
    private let deviceSignal = KomaAsyncSignal()
    private let readySignal = KomaAsyncSignal()
    private var others: [String] = []

    init(deviceTimeout: Duration = .seconds(60), catalogTimeout: Duration = .seconds(120)) {
        self.deviceTimeout = deviceTimeout
        self.catalogTimeout = catalogTimeout
    }

    nonisolated func setDisconnectHandler(_ handler: (@Sendable (String) -> Void)?) {
        callbacks.withLock { $0.onDisconnect = handler }
    }

    deinit {
        let cam = camera
        if !started, cam == nil { return }
        let box = KomaUncheckedBox((browser, cam, proxy))
        DispatchQueue.main.async {
            box.value.1?.delegate = nil
            box.value.0.delegate = nil
            box.value.0.stop()
            _ = box.value.2
        }
    }

    private func stopBrowsing() {
        let cam = camera
        let p = proxy
        let wasStarted = started
        started = false
        cam?.delegate = nil
        browser.delegate = nil
        if wasStarted {
            browser.stop()
        }
        if let p {
            let box = KomaUncheckedBox(p)
            DispatchQueue.main.async { _ = box.value }
        }
        proxy = nil
    }

    func connect() async throws {
        try Task.checkCancellation()
        closingByClient = false
        notifiedDisconnect = false

        #if os(iOS)
        let preContents = await KomaICAuthorizationBridge.currentContentsStatus(browser: browser, timeout: .seconds(3))
        try Task.checkCancellation()
        emit("iOS pre-browse contents auth: \(preContents.rawValue)")
        if KomaUSBAuthorizationPolicy.preBrowseDecision(contents: preContents, control: nil) == .failDenied {
            throw ImportError.notAuthorized("Allow Koma to read external camera photos in Settings › Privacy & Security.")
        }
        #endif

        if !started {
            started = true
            let p = PhotoSourceDelegateProxy(owner: self)
            proxy = p
            browser.delegate = p
            let mask = ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
            browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue: mask) ?? .camera
            browser.start()
            emit("browsing for USB cameras (card reader, mask 0x\(String(browser.browsedDeviceTypeMask.rawValue, radix: 16)))")
        }

        if camera == nil, let existing = browser.devices {
            for dev in existing {
                deviceAdded(dev)
            }
        }
        if camera == nil {
            _ = await deviceSignal.wait(timeout: deviceTimeout)
            try Task.checkCancellation()
        }
        guard let camera else {
            stopBrowsing()
            let seen = others.isEmpty ? "" : " (saw only: \(others.joined(separator: ", ")))"
            throw ImportError.noCamera(
                "No Fujifilm camera on USB\(seen). Camera on, CONNECTION MODE › USB CARD READER, USB POWER SUPPLY/COMM SETTING › AUTO, and a data cable (not charge-only)."
            )
        }

        #if os(iOS)
        if preContents != .authorized {
            let postContents = await KomaICAuthorizationBridge.requestContents(browser: browser, timeout: .seconds(20))
            try Task.checkCancellation()
            emit("iOS pre-session contents auth: \(postContents.rawValue)")
            if KomaUSBAuthorizationPolicy.preSessionDecision(
                contents: postContents,
                control: nil,
                requireControl: false
            ) == .failDenied {
                stopBrowsing()
                throw ImportError.notAuthorized("Allow Koma to read external camera photos in Settings › Privacy & Security.")
            }
            if postContents == .timedOut {
                stopBrowsing()
                throw ImportError.timeout("waiting for iOS external camera permission")
            }
        }
        #endif

        if !sessionOpen {
            let camBox = KomaUncheckedBox(camera)
            let queue = commandQueue
            try await openUSBSession(
                camera: camBox, queue: queue,
                timeoutError: ImportError.timeout("opening the USB session"),
                failure: { ImportError.link($0) }
            )
            guard self.camera === camera, !closingByClient else {
                queue.async { camBox.value.requestCloseSession(options: [:]) { @Sendable _ in } }
                throw CancellationError()
            }
            sessionOpen = true
            if Task.isCancelled {
                await close()
                throw CancellationError()
            }
            emit("session open on \(camera.name ?? "camera")")
        }

        if !catalogReady {
            let t0 = ContinuousClock.now
            let progress = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(5))
                    guard let self, let cam = self.camera, !self.catalogReady else { return }
                    self.emit("camera still listing its card: \(cam.contentCatalogPercentCompleted)% (\(cam.mediaFiles?.count ?? 0) files so far)")
                }
            }
            let ready = await readySignal.wait(timeout: catalogTimeout)
            progress.cancel()
            if Task.isCancelled {
                await close()
                throw CancellationError()
            }
            emit(ready
                ? "card listed in \(ContinuousClock.now - t0)"
                : "card still listing after \(catalogTimeout); going ahead with \(camera.mediaFiles?.count ?? 0) files")
        }
    }

    // MARK: PhotoSource

    func list(hint: ListHint) async throws -> [ImportItem] {
        if camera == nil || !sessionOpen { try await connect() }
        guard let camera else { throw ImportError.noCamera("The camera went away.") }
        var out: [ImportItem] = []
        var seen = Set<ObjectIdentifier>()
        func add(_ f: ICCameraFile) {
            guard seen.insert(ObjectIdentifier(f)).inserted, let name = f.name, !name.isEmpty else { return }
            let id = "icc:\(f.ptpObjectHandle):\(name)"
            files[id] = f
            let date = f.exifCreationDate ?? f.creationDate ?? f.fileCreationDate
            out.append(ImportItem(
                id: id,
                name: name,
                size: f.fileSize > 0 ? Int(f.fileSize) : nil,
                captured: date.map { CaptureTime(date: $0) },
                camera: cameraName
            ))
        }
        for item in camera.mediaFiles ?? [] {
            guard let f = item as? ICCameraFile else { continue }
            add(f)
            if let raw = f.pairedRawImage { add(raw) }
        }
        emit("ImageCaptureCore lists \(out.count) files")
        return out
    }

    func thumbnail(for item: ImportItem) async throws -> Data? {
        let f = try file(item)
        let box = KomaUncheckedBox(f)
        let queue = commandQueue
        return await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            queue.async {
                box.value.requestThumbnailData(options: [.imageSourceThumbnailMaxPixelSize: 320]) { @Sendable data, error in
                    cont.resume(returning: error == nil ? data : nil)
                }
            }
        }
    }

    func read(_ item: ImportItem, offset: Int, length: Int) async throws -> Data? {
        let f = try file(item)
        let box = KomaUncheckedBox(f)
        let queue = commandQueue
        return await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            queue.async {
                box.value.requestReadData(atOffset: off_t(offset), length: off_t(length)) { @Sendable data, error in
                    cont.resume(returning: error == nil ? data : nil)
                }
            }
        }
    }

    func download(_ item: ImportItem, to destination: URL, progress: @escaping @Sendable (Int, Int?) -> Void) async throws -> Int {
        try Task.checkCancellation()
        let f = try file(item)
        let file = KomaUncheckedBox(f)
        let size = try await KomaUSBDownload.run(
            to: destination, queue: commandQueue,
            timeout: .seconds(60 + (item.size ?? 0) / 1_000_000),
            name: item.name
        ) { directory, completion in
            file.value.requestDownload(options: [
                .downloadsDirectoryURL: directory,
                .saveAsFilename: destination.lastPathComponent,
                .overwrite: true,
                .deleteAfterSuccessfulDownload: false,
            ], completion: completion)
        }
        progress(size, item.size)
        return size
    }

    func close() async {
        closingByClient = true
        let activeCamera = camera
        let wasOpen = sessionOpen
        sessionOpen = false
        catalogReady = false
        camera = nil
        cameraName = nil
        files = [:]
        deviceSignal.fireAll()
        readySignal.fireAll()

        if let activeCamera, wasOpen {
            let camBox = KomaUncheckedBox(activeCamera)
            let queue = commandQueue
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let once = KomaOnceFlag()
                queue.async {
                    camBox.value.requestCloseSession(options: [:]) { @Sendable _ in
                        if once.claim() { cont.resume() }
                    }
                }
                Task.detached {
                    try? await Task.sleep(for: .seconds(5))
                    if once.claim() { cont.resume() }
                }
            }
            emit("USB card-reader session closed")
        }
        stopBrowsing()
    }

    // MARK: Internals

    private func file(_ item: ImportItem) throws -> ICCameraFile {
        guard let f = files[item.id] else {
            throw ImportError.invalid("\(item.name) isn't on this camera's list")
        }
        return f
    }

    fileprivate func deviceAdded(_ device: ICDevice) {
        guard started, !closingByClient, camera == nil, let found = device as? ICCameraDevice else { return }
        let name = found.name ?? "camera"
        let vid = Int(found.usbVendorID)
        let pid = Int(found.usbProductID)
        guard KomaUSBDeviceMatcher.isFujifilmCamera(vendorID: vid, name: found.name) else {
            others.append(name)
            emit("ignoring \(name) (VID 0x\(String(vid, radix: 16)), PID 0x\(String(pid, radix: 16)))")
            return
        }
        camera = found
        cameraName = found.name
        found.delegate = proxy
        emit("found \(name) (VID 0x\(String(vid, radix: 16)), PID 0x\(String(pid, radix: 16)), transport \(found.transportType ?? "?"))")
        deviceSignal.fireAll()
    }

    fileprivate func deviceRemoved(_ device: ICDevice) {
        guard let camera, device == camera else { return }
        emit("camera unplugged")
        self.camera = nil
        cameraName = nil
        sessionOpen = false
        catalogReady = false
        files = [:]
        deviceSignal.fireAll()
        readySignal.fireAll()
        stopBrowsing()
        notifyUnexpectedDisconnect("USB-C camera unplugged.")
    }

    fileprivate func sessionClosed(_ device: ICDevice, _ error: (any Error)?) {
        guard let camera, device == camera else { return }
        let detail = error.map { " (\($0.localizedDescription))" } ?? ""
        emit("USB card-reader session closed by ImageCaptureCore\(detail)")
        sessionOpen = false
        catalogReady = false
        readySignal.fireAll()
        if !closingByClient {
            self.camera = nil
            cameraName = nil
            files = [:]
            stopBrowsing()
            notifyUnexpectedDisconnect("USB-C card-reader session closed\(detail).")
        }
    }

    fileprivate func catalogComplete(_ device: ICDevice) {
        guard let camera, device == camera else { return }
        catalogReady = true
        readySignal.fireAll()
    }

    fileprivate func noteLifecycle(_ message: String) {
        emit(message)
    }

    private func notifyUnexpectedDisconnect(_ reason: String) {
        guard !closingByClient, !notifiedDisconnect else { return }
        notifiedDisconnect = true
        let handler = callbacks.withLock { $0.onDisconnect }
        handler?(reason)
    }

    private func emit(_ s: String) {
        let sink = callbacks.withLock { $0.trace }
        sink?("usb: " + s)
    }
}

private nonisolated final class PhotoSourceDelegateProxy: NSObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate, @unchecked Sendable {
    weak var owner: KomaUSBPhotoSource?

    init(owner: KomaUSBPhotoSource) {
        self.owner = owner
    }

    private func hop(_ device: ICDevice, _ body: @escaping @MainActor (KomaUSBPhotoSource, ICDevice) -> Void) {
        let box = KomaUncheckedBox(device)
        let owner = owner
        Task { @MainActor in
            guard let owner else { return }
            body(owner, box.value)
        }
    }

    private func hopNote(_ message: String) {
        let owner = owner
        Task { @MainActor in
            owner?.noteLifecycle(message)
        }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        hop(device) { $0.deviceAdded($1) }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        hop(device) { $0.deviceRemoved($1) }
    }

    #if os(iOS)
    func deviceBrowserWillSuspendOperations(_ browser: ICDeviceBrowser) {
        hopNote("ImageCaptureCore will suspend card-reader operations")
    }

    func deviceBrowserDidSuspendOperations(_ browser: ICDeviceBrowser) {
        hopNote("ImageCaptureCore suspended card-reader operations")
    }

    func deviceBrowserDidCancelSuspendOperations(_ browser: ICDeviceBrowser) {
        hopNote("ImageCaptureCore cancelled card-reader suspension")
    }

    func deviceBrowserDidResumeOperations(_ browser: ICDeviceBrowser) {
        hopNote("ImageCaptureCore resumed card-reader operations")
    }
    #endif

    func didRemove(_ device: ICDevice) {
        hop(device) { $0.deviceRemoved($1) }
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {}

    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        let boxed = error.map { KomaUncheckedBox($0 as any Error) }
        hop(device) { owner, dev in owner.sessionClosed(dev, boxed?.value) }
    }

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        hop(device) { $0.catalogComplete($1) }
    }

    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}
#endif
