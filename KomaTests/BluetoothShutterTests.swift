import Combine
import Foundation
import FujiKit
import Testing
@testable import Koma

@MainActor
@Suite(.serialized)
struct BluetoothShutterTests {
    // MARK: - Wire Protocol & Strict FIFO Serialization

    @Test func wireBytesMatchFujifilmShutterProtocolAndReadOnlyGuardStaysIntact() async throws {
        let gatt = StrictShutterGATT(hasShutter: true)
        let driver = FujiShutterDriver(link: gatt)

        try await driver.send(.focusPress)
        try await driver.send(.shutterPress)
        try await driver.send(.release)

        let expected: [(String, Data)] = [
            (FujiBLE.shutter, Data([0x01, 0x00])),
            (FujiBLE.shutter, Data([0x03, 0x00])),
            (FujiBLE.shutter, Data([0x01, 0x00])),
            (FujiBLE.shutter, Data([0x02, 0x00])),
            (FujiBLE.shutter, Data([0x01, 0x00])),
            (FujiBLE.shutter, Data([0x00, 0x00])),
        ]
        #expect(gatt.writes.count == expected.count)
        for (actual, want) in zip(gatt.writes, expected) {
            #expect(actual.characteristic == want.0)
            #expect(actual.value == want.1)
        }
        #expect(gatt.busyCollisions == 0)
        // Confirm ReadOnlyGATT was NOT loosened for shutter writes.
        #expect(!ReadOnlyGATT.isAllowed(FujiBLE.shutter, Data([0x01, 0x00])))
        #expect(!ReadOnlyGATT.isAllowed(FujiBLE.shutter, Data([0x02, 0x00])))
    }

    @Test func rapidOverlappingCommandsSerializeStrictlyInFIFOWithoutBusyErrors() async throws {
        let gatt = GatedShutterGATT()
        let driver = FujiShutterDriver(link: gatt)

        async let first: Void = driver.send(.focusPress)
        async let second: Void = driver.send(.shutterPress)
        async let third: Void = driver.send(.release)
        async let fourth: Void = driver.send(.shutterPress)
        async let fifth: Void = driver.send(.release)

        // Complete all 10 individual ATT writes one at a time while all 5 callers are queued.
        for index in 1...10 {
            try await wait { gatt.inFlightWrite != nil && gatt.writes.count == index }
            #expect(gatt.busyCollisions == 0)
            gatt.completeCurrentWrite(.success(()))
        }

        try await first
        try await second
        try await third
        try await fourth
        try await fifth

        #expect(gatt.busyCollisions == 0)
        let expectedPackets: [Data] = [
            Data([0x01, 0x00]), Data([0x03, 0x00]),
            Data([0x01, 0x00]), Data([0x02, 0x00]),
            Data([0x01, 0x00]), Data([0x00, 0x00]),
            Data([0x01, 0x00]), Data([0x02, 0x00]),
            Data([0x01, 0x00]), Data([0x00, 0x00]),
        ]
        #expect(gatt.writes.map(\.value) == expectedPackets)
    }

    @Test func staleDriverCannotWriteAfterInvalidationOrReconnect() async throws {
        let oldGATT = StrictShutterGATT(hasShutter: true)
        let staleDriver = FujiShutterDriver(link: oldGATT)
        let newGATT = StrictShutterGATT(hasShutter: true)
        let freshDriver = FujiShutterDriver(link: newGATT)

        try await staleDriver.send(.focusPress)
        #expect(oldGATT.writes.count == 2)

        staleDriver.invalidate()
        #expect(!staleDriver.isAvailable)

        await #expect(throws: FujiBLEError.self) {
            try await staleDriver.send(.release)
        }
        #expect(oldGATT.writes.count == 2)

        try await freshDriver.send(.shutterPress)
        #expect(newGATT.writes.count == 2)
        #expect(oldGATT.writes.count == 2)
    }

    // MARK: - Single Shot, Continuous Hold & AF Hold

    @Test func afPressAndHoldSendsFocusThenRelease() async throws {
        let gatt = StrictShutterGATT(hasShutter: true)
        let driver = FujiShutterDriver(link: gatt)
        let service = makeService()
        service.attach(transport: driver)

        #expect(service.phase == .idle)
        service.beginFocus()
        #expect(service.phase == .focusing)
        #expect(service.isFocusing)
        #expect(service.isBusy)

        // Mode & timer changes are blocked while focusing.
        service.selectMode(.bulb)
        service.selectSelfTimer(.fiveSeconds)
        #expect(service.mode == .shutter)
        #expect(service.selfTimer == .off)

        service.endFocus()
        #expect(service.phase == .idle)
        try await wait { gatt.writes.count == 4 }
        #expect(gatt.writes.map(\.value) == [
            Data([0x01, 0x00]), Data([0x03, 0x00]),
            Data([0x01, 0x00]), Data([0x00, 0x00]),
        ])
    }

    @Test func singleShotTapSendsPressPulseReleaseAndShowsTriggeredConfirmation() async throws {
        let gatt = StrictShutterGATT(hasShutter: true)
        let driver = FujiShutterDriver(link: gatt)
        let clock = TestClock()
        let sleeper = TestSleeper()
        let service = BluetoothShutterService(
            now: { clock.now },
            sleep: { try await sleeper.sleep($0) },
            holdThreshold: .milliseconds(240),
            singleShotPulseDuration: .milliseconds(120),
            triggeredDisplayDuration: .milliseconds(750),
            stopwatchInterval: .milliseconds(100),
            observeAppLifecycle: false
        )
        defer { sleeper.cancelAll() }
        service.attach(transport: driver)

        // Quick tap: down then up after 40ms (< 240ms hold threshold).
        service.beginShutterTouch()
        try await wait { gatt.writes.count == 2 }
        #expect(gatt.writes.map(\.value) == [Data([0x01, 0x00]), Data([0x02, 0x00])])
        #expect(service.phase == .idle)

        clock.advance(by: 0.04)
        service.endShutterTouch()

        // Waits remaining ~80ms of the minimum pulse before releasing.
        try await wait { sleeper.pending.contains(.milliseconds(80)) }
        try sleeper.resume(.milliseconds(80))

        try await wait { gatt.writes.count == 4 && service.phase == .triggered }
        #expect(gatt.writes.map(\.value) == [
            Data([0x01, 0x00]), Data([0x02, 0x00]),
            Data([0x01, 0x00]), Data([0x00, 0x00]),
        ])

        // Triggered confirmation clears back to idle after 750ms.
        try await wait { sleeper.pending.contains(.milliseconds(750)) }
        try sleeper.resume(.milliseconds(750))
        try await wait { service.phase == .idle }
    }

    @Test func continuousHoldPromotesToHoldingShutterAt240msAndReleasesOnLift() async throws {
        let gatt = StrictShutterGATT(hasShutter: true)
        let driver = FujiShutterDriver(link: gatt)
        let clock = TestClock()
        let sleeper = TestSleeper()
        let service = BluetoothShutterService(
            now: { clock.now },
            sleep: { try await sleeper.sleep($0) },
            holdThreshold: .milliseconds(240),
            singleShotPulseDuration: .milliseconds(120),
            triggeredDisplayDuration: .milliseconds(750),
            stopwatchInterval: .milliseconds(100),
            observeAppLifecycle: false
        )
        defer { sleeper.cancelAll() }
        service.attach(transport: driver)

        service.beginShutterTouch()
        try await wait { gatt.writes.count == 2 && sleeper.pending.contains(.milliseconds(240)) }

        clock.advance(by: 0.24)
        try sleeper.resume(.milliseconds(240))
        try await wait { service.phase == .holdingShutter }
        #expect(service.isHoldingShutter)
        #expect(service.isBusy)
        // Still holding S2 — no Release written yet.
        #expect(gatt.writes.count == 2)

        clock.advance(by: 0.8)
        service.endShutterTouch()

        try await wait { gatt.writes.count == 4 && service.phase == .triggered }
        #expect(gatt.writes.map(\.value) == [
            Data([0x01, 0x00]), Data([0x02, 0x00]),
            Data([0x01, 0x00]), Data([0x00, 0x00]),
        ])
    }

    // MARK: - Bulb Mode & Safety Auto-Release

    @Test func bulbModeLocksUpdatesStopwatchAndUnlocksOnSecondTap() async throws {
        let gatt = StrictShutterGATT(hasShutter: true)
        let driver = FujiShutterDriver(link: gatt)
        let clock = TestClock()
        let sleeper = TestSleeper()
        let service = BluetoothShutterService(
            now: { clock.now },
            sleep: { try await sleeper.sleep($0) },
            stopwatchInterval: .milliseconds(100),
            observeAppLifecycle: false
        )
        defer { sleeper.cancelAll() }
        service.attach(transport: driver)

        service.selectMode(.bulb)
        #expect(service.mode == .bulb)

        service.handleShutterTap()
        #expect(service.isBulbLocked)
        #expect(service.phase == .bulbLocked(elapsed: 0))
        try await wait { gatt.writes.count == 2 && sleeper.pending.contains(.milliseconds(100)) }
        #expect(gatt.writes.map(\.value) == [Data([0x01, 0x00]), Data([0x02, 0x00])])

        clock.advance(by: 24.64)
        try sleeper.resume(.milliseconds(100))
        try await wait {
            if case .bulbLocked(let elapsed) = service.phase { return elapsed >= 24.6 }
            return false
        }
        #expect(BluetoothShutterService.formatBulbElapsed(0) == "00:00.0")
        #expect(BluetoothShutterService.formatBulbElapsed(24.64) == "00:24.6")
        #expect(BluetoothShutterService.formatBulbElapsed(65.39) == "01:05.3")

        // Second tap unlocks Bulb and sends Release.
        service.handleShutterTap()
        #expect(!service.isBulbLocked)
        #expect(service.phase == .idle)
        try await wait { gatt.writes.count == 4 }
        #expect(gatt.writes.map(\.value) == [
            Data([0x01, 0x00]), Data([0x02, 0x00]),
            Data([0x01, 0x00]), Data([0x00, 0x00]),
        ])
    }

    @Test func bulbAutoReleasesOnDismissBackgroundAndBLEHandoff() async throws {
        // 1. Sheet dismiss
        do {
            let gatt = StrictShutterGATT(hasShutter: true)
            let driver = FujiShutterDriver(link: gatt)
            let service = makeService()
            service.attach(transport: driver)
            service.selectMode(.bulb)
            service.handleShutterTap()
            try await wait { gatt.writes.count == 2 }

            service.handleSheetDisappear()
            #expect(!service.isBulbLocked && service.phase == .idle)
            try await wait { gatt.writes.count == 4 }
            #expect(gatt.writes.suffix(2).map(\.value) == [Data([0x01, 0x00]), Data([0x00, 0x00])])
        }

        // 2. App resign active / background
        do {
            let gatt = StrictShutterGATT(hasShutter: true)
            let driver = FujiShutterDriver(link: gatt)
            let service = makeService()
            service.attach(transport: driver)
            service.selectMode(.bulb)
            service.handleShutterTap()
            try await wait { gatt.writes.count == 2 }

            service.handleAppResignActive()
            #expect(!service.isBulbLocked && service.phase == .idle)
            try await wait { gatt.writes.count == 4 }
            #expect(gatt.writes.suffix(2).map(\.value) == [Data([0x01, 0x00]), Data([0x00, 0x00])])
        }

        // 3. Before Wi-Fi wake or BLE settings backup: Release completes strictly before handoff write.
        do {
            let gatt = StrictShutterGATT(hasShutter: true)
            let driver = FujiShutterDriver(link: gatt)
            let service = makeService()
            service.attach(transport: driver)
            service.selectMode(.bulb)
            service.handleShutterTap()
            try await wait { gatt.writes.count == 2 }
            #expect(service.needsWireRelease)

            await service.releaseAndReset()
            #expect(!service.needsWireRelease)
            #expect(!service.isBulbLocked && service.phase == .idle)
            #expect(gatt.writes.count == 4)

            // Simulate subsequent Wi-Fi wake / backup write on the shared link.
            try await gatt.write(FujiBLE.functionLaunch, Data([0x03, 0x00]))
            try await gatt.write(FujiBLE.backupRequest, FujiBLE.backupRequestSettings)
            #expect(gatt.writes.map(\.characteristic) == [
                FujiBLE.shutter, FujiBLE.shutter,
                FujiBLE.shutter, FujiBLE.shutter,
                FujiBLE.functionLaunch,
                FujiBLE.backupRequest,
            ])
        }
    }

    // MARK: - Self-Timer Countdown

    @Test func selfTimerCountdownCompletesAndFiresSingleShot() async throws {
        let gatt = StrictShutterGATT(hasShutter: true)
        let driver = FujiShutterDriver(link: gatt)
        let sleeper = TestSleeper()
        let service = BluetoothShutterService(
            sleep: { try await sleeper.sleep($0) },
            singleShotPulseDuration: .milliseconds(120),
            triggeredDisplayDuration: .milliseconds(750),
            observeAppLifecycle: false
        )
        defer { sleeper.cancelAll() }
        service.attach(transport: driver)

        service.selectSelfTimer(.twoSeconds)
        service.handleShutterTap()
        #expect(service.phase == .countingDown(remaining: 2))
        #expect(gatt.writes.isEmpty)

        try await wait { sleeper.pending == [.seconds(1)] }
        try sleeper.resume(.seconds(1))
        try await wait { service.phase == .countingDown(remaining: 1) && sleeper.pending == [.seconds(1)] }
        #expect(gatt.writes.isEmpty)

        try sleeper.resume(.seconds(1))
        try await wait { gatt.writes.count == 2 && sleeper.pending.contains(.milliseconds(120)) }
        #expect(gatt.writes.map(\.value) == [Data([0x01, 0x00]), Data([0x02, 0x00])])

        try sleeper.resume(.milliseconds(120))
        try await wait { gatt.writes.count == 4 && service.phase == .triggered }
        #expect(gatt.writes.map(\.value) == [
            Data([0x01, 0x00]), Data([0x02, 0x00]),
            Data([0x01, 0x00]), Data([0x00, 0x00]),
        ])
    }

    @Test func selfTimerCountdownCancellationSendsNoWireCommands() async throws {
        let gatt = StrictShutterGATT(hasShutter: true)
        let driver = FujiShutterDriver(link: gatt)
        let sleeper = TestSleeper()
        let service = BluetoothShutterService(
            sleep: { try await sleeper.sleep($0) },
            observeAppLifecycle: false
        )
        defer { sleeper.cancelAll() }
        service.attach(transport: driver)

        service.selectSelfTimer(.fiveSeconds)
        service.handleShutterTap()
        #expect(service.phase == .countingDown(remaining: 5))
        try await wait { sleeper.pending == [.seconds(1)] }

        // Tapping shutter button again during countdown cancels it.
        service.handleShutterTap()
        #expect(service.phase == .idle)
        #expect(!service.isCountingDown)
        #expect(gatt.writes.isEmpty)
    }

    @Test func selfTimerInBulbModeLocksBulbAfterCountdown() async throws {
        let gatt = StrictShutterGATT(hasShutter: true)
        let driver = FujiShutterDriver(link: gatt)
        let sleeper = TestSleeper()
        let service = BluetoothShutterService(
            sleep: { try await sleeper.sleep($0) },
            stopwatchInterval: .milliseconds(100),
            observeAppLifecycle: false
        )
        defer { sleeper.cancelAll() }
        service.attach(transport: driver)

        service.selectMode(.bulb)
        service.selectSelfTimer(.twoSeconds)
        service.handleShutterTap()
        #expect(service.phase == .countingDown(remaining: 2))

        try await wait { sleeper.pending == [.seconds(1)] }
        try sleeper.resume(.seconds(1))
        try await wait { service.phase == .countingDown(remaining: 1) && sleeper.pending == [.seconds(1)] }
        try sleeper.resume(.seconds(1))

        try await wait { service.isBulbLocked && gatt.writes.count == 2 }
        #expect(gatt.writes.map(\.value) == [Data([0x01, 0x00]), Data([0x02, 0x00])])

        service.handleShutterTap()
        #expect(!service.isBulbLocked && service.phase == .idle)
        try await wait { gatt.writes.count == 4 }
        #expect(gatt.writes.suffix(2).map(\.value) == [Data([0x01, 0x00]), Data([0x00, 0x00])])
    }

    // MARK: - Disconnect & Capability Detection & Demo Mode

    @Test func disconnectCancelsTimersAndResetsOfflineWithoutDeadLinkWrites() async throws {
        let gatt = StrictShutterGATT(hasShutter: true)
        let driver = FujiShutterDriver(link: gatt)
        let sleeper = TestSleeper()
        let service = BluetoothShutterService(
            sleep: { try await sleeper.sleep($0) },
            observeAppLifecycle: false
        )
        defer { sleeper.cancelAll() }
        service.attach(transport: driver)

        service.selectMode(.bulb)
        service.handleShutterTap()
        try await wait { gatt.writes.count == 2 }
        #expect(service.isBulbLocked)

        // Simulate BLE disconnect (`GeotagCameraService.resetLink`): invalidate driver + detach.
        gatt.isLinkUp = false
        driver.invalidate()
        service.detachForDisconnect()

        #expect(service.phase == .offline)
        #expect(!service.isConnected)
        #expect(!service.isBulbLocked)
        #expect(!service.needsWireRelease)
        // Must NOT attempt Release write on the dead link.
        #expect(gatt.writes.count == 2)
    }

    @Test func capabilityDetectionAndDemoModeState() async throws {
        let supportedLink = StrictShutterGATT(hasShutter: true)
        let unsupportedLink = StrictShutterGATT(hasShutter: false)

        #expect(await GeotagCameraService.detectShutterCapability(on: supportedLink))
        #expect(!(await GeotagCameraService.detectShutterCapability(on: unsupportedLink)))

        let cameraService = GeotagCameraService()
        #expect(!cameraService.shutterAvailable)

        cameraService.applyDemoState(
            state: .ready,
            pairedCamera: PairedCamera(identifier: UUID(), name: "X-E5", fujifilmVariant: .secure),
            lastAcknowledgedGeotag: nil,
            syncCount: 1,
            isActive: true
        )
        #expect(cameraService.shutterAvailable)

        cameraService.setActive(false)
        #expect(!cameraService.shutterAvailable)

        cameraService.setActive(true)
        #expect(cameraService.shutterAvailable)

        cameraService.failed(FujiBLEError.disconnected("dropped"), dropped: true)
        #expect(!cameraService.shutterAvailable)

        // Demo mode on BluetoothShutterService works without a live GATT transport.
        let shutter = makeService()
        shutter.setDemoConnected(true)
        #expect(shutter.isConnected && shutter.phase == .idle)

        shutter.selectMode(.bulb)
        shutter.handleShutterTap()
        #expect(shutter.isBulbLocked)

        shutter.setDemoConnected(false)
        #expect(!shutter.isConnected && shutter.phase == .offline)
    }

    // MARK: - Adversarial Audit Regression Tests

    @Test func releaseAndResetHonorsTimeoutWhenWriteStalls() async throws {
        let gatt = GatedShutterGATT()
        let driver = FujiShutterDriver(link: gatt)
        let sleeper = TestSleeper()
        let service = BluetoothShutterService(
            sleep: { try await sleeper.sleep($0) },
            stopwatchInterval: .milliseconds(100),
            observeAppLifecycle: false
        )
        defer { sleeper.cancelAll() }
        service.attach(transport: driver)

        // Lock Bulb and complete the 2 press writes.
        service.selectMode(.bulb)
        service.handleShutterTap()
        for index in 1...2 {
            try await wait { gatt.inFlightWrite != nil && gatt.writes.count == index }
            gatt.completeCurrentWrite(.success(()))
        }
        #expect(service.isBulbLocked)
        #expect(service.needsWireRelease)

        // Start releaseAndReset while the camera stalls on the Release prefix write.
        var releaseCompleted = false
        let handoffTask = Task { @MainActor in
            await service.releaseAndReset(timeout: .milliseconds(600))
            releaseCompleted = true
        }

        // Wait until Release prefix [01 00] is in flight AND the 600ms timeout sleeper is armed.
        try await wait { gatt.inFlightWrite != nil && gatt.writes.count == 3 && sleeper.pending.contains(.milliseconds(600)) }
        #expect(!releaseCompleted)

        // Fire the 600ms timeout without completing the stalled GATT write.
        try sleeper.resume(.milliseconds(600))
        await handoffTask.value
        #expect(releaseCompleted)
        #expect(!service.isBulbLocked)
        #expect(service.phase == .idle)

        // Complete the in-flight Release writes cleanly afterwards; queue drains without busy errors.
        gatt.completeCurrentWrite(.success(()))
        try await wait { gatt.inFlightWrite != nil && gatt.writes.count == 4 }
        gatt.completeCurrentWrite(.success(()))
        try await wait { !driver.hasPendingWrites }
        #expect(gatt.busyCollisions == 0)
    }

    @Test func releaseAndResetWaitsForAlreadyQueuedReleaseBeforeBLEHandoff() async throws {
        let gatt = GatedShutterGATT()
        let driver = FujiShutterDriver(link: gatt)
        let service = makeService()
        service.attach(transport: driver)

        // Lock Bulb and complete the 2 press writes.
        service.selectMode(.bulb)
        service.handleShutterTap()
        for index in 1...2 {
            try await wait { gatt.inFlightWrite != nil && gatt.writes.count == index }
            gatt.completeCurrentWrite(.success(()))
        }

        // User unlocks Bulb, which asynchronously enqueues Release (not yet finished on wire).
        service.handleShutterTap()
        #expect(!service.isBulbLocked)
        try await wait { gatt.inFlightWrite != nil && gatt.writes.count == 3 }
        #expect(service.needsWireRelease)

        // Immediately start BLE handoff (e.g. Wi-Fi wake / Pause / Backup) while Release is mid-flight.
        var handoffReady = false
        let handoffTask = Task { @MainActor in
            await service.releaseAndReset(timeout: .seconds(5))
            handoffReady = true
        }

        // Must NOT proceed until Release finishes writing both packets.
        await Task.yield()
        #expect(!handoffReady)

        // Finish Release prefix [01 00], still waiting for payload [00 00].
        gatt.completeCurrentWrite(.success(()))
        try await wait { gatt.inFlightWrite != nil && gatt.writes.count == 4 }
        #expect(!handoffReady)

        // Finish Release payload [00 00]: handoff unblocks immediately without sending a duplicate Release.
        gatt.completeCurrentWrite(.success(()))
        await handoffTask.value
        #expect(handoffReady)
        #expect(!service.needsWireRelease)
        #expect(gatt.writes.count == 4)
        #expect(gatt.writes.suffix(2).map(\.value) == [Data([0x01, 0x00]), Data([0x00, 0x00])])
    }

    @Test func midCommandWriteFailureResetsUIStateAndRecoversQueue() async throws {
        // 1. Quick tap where [01 00] succeeds and [02 00] fails AFTER finger lift: must NOT report .triggered.
        do {
            let gatt = GatedShutterGATT()
            let driver = FujiShutterDriver(link: gatt)
            let clock = TestClock()
            let sleeper = TestSleeper()
            let service = BluetoothShutterService(
                now: { clock.now },
                sleep: { try await sleeper.sleep($0) },
                holdThreshold: .milliseconds(240),
                singleShotPulseDuration: .milliseconds(120),
                triggeredDisplayDuration: .milliseconds(750),
                observeAppLifecycle: false
            )
            defer { sleeper.cancelAll() }
            service.attach(transport: driver)

            #expect(service.beginShutterTouch())
            // Complete prefix [01 00], pause at payload [02 00].
            try await wait { gatt.inFlightWrite != nil && gatt.writes.count == 1 }
            gatt.completeCurrentWrite(.success(()))
            try await wait { gatt.inFlightWrite != nil && gatt.writes.count == 2 }

            // User lifts finger after 40ms while [02 00] is still in flight.
            clock.advance(by: 0.04)
            service.endShutterTouch()
            try await wait { sleeper.pending.contains(.milliseconds(80)) }

            // Now [02 00] fails with a transient non-disconnect error.
            gatt.completeCurrentWrite(.failure(FujiBLEError.busy))
            try await wait { !service.isBusy && service.phase == .idle }

            // Must NOT show .triggered or send a spurious Release.
            #expect(service.phase == .idle)
            #expect(!service.needsWireRelease)
            #expect(gatt.writes.count == 2)

            // Queue must NOT be wedged: a subsequent AF press succeeds cleanly.
            #expect(service.beginFocus())
            try await wait { gatt.inFlightWrite != nil && gatt.writes.count == 3 }
            gatt.completeCurrentWrite(.success(()))
            try await wait { gatt.inFlightWrite != nil && gatt.writes.count == 4 }
            gatt.completeCurrentWrite(.success(()))
            #expect(service.phase == .focusing)
        }

        // 2. Bulb press transient failure unlocks Bulb cleanly instead of getting stuck.
        do {
            let gatt = GatedShutterGATT()
            let driver = FujiShutterDriver(link: gatt)
            let service = makeService()
            service.attach(transport: driver)

            service.selectMode(.bulb)
            service.handleShutterTap()
            #expect(service.isBulbLocked)

            try await wait { gatt.inFlightWrite != nil && gatt.writes.count == 1 }
            gatt.completeCurrentWrite(.failure(FujiBLEError.busy))
            try await wait { !service.isBulbLocked && service.phase == .idle }
            #expect(!service.needsWireRelease)
        }
    }

    @Test func selfTimerTransitionsDirectlyWithoutIdleFlashAndRejectsRapidRePress() async throws {
        let gatt = StrictShutterGATT(hasShutter: true)
        let driver = FujiShutterDriver(link: gatt)
        let sleeper = TestSleeper()
        let service = BluetoothShutterService(
            sleep: { try await sleeper.sleep($0) },
            singleShotPulseDuration: .milliseconds(120),
            triggeredDisplayDuration: .milliseconds(750),
            observeAppLifecycle: false
        )
        defer { sleeper.cancelAll() }
        service.attach(transport: driver)

        var observedPhases: [BluetoothShutterPhase] = []
        let cancellable = service.$phase.sink { observedPhases.append($0) }
        defer { cancellable.cancel() }

        service.selectSelfTimer(.twoSeconds)
        service.handleShutterTap()
        try await wait { sleeper.pending == [.seconds(1)] }
        try sleeper.resume(.seconds(1))
        try await wait { service.phase == .countingDown(remaining: 1) && sleeper.pending == [.seconds(1)] }
        try sleeper.resume(.seconds(1))

        // Immediately enters .triggered once S2 is sent, with NO .idle flash between countingDown(1) and triggered.
        try await wait { gatt.writes.count == 2 && service.phase == .triggered }
        let lastTwo = Array(observedPhases.suffix(2))
        #expect(lastTwo == [.countingDown(remaining: 1), .triggered])

        // Rapid touch during single-shot pulse is rejected cleanly.
        #expect(!service.beginShutterTouch())

        try await wait { sleeper.pending.contains(.milliseconds(120)) }
        try sleeper.resume(.milliseconds(120))
        try await wait { gatt.writes.count == 4 && !service.isBusy }

        // Changing self-timer immediately clears .triggered back to .idle.
        service.selectSelfTimer(.fiveSeconds)
        #expect(service.phase == .idle)
        #expect(service.selfTimer == .fiveSeconds)
    }

    // MARK: - Test Helpers

    private func makeService() -> BluetoothShutterService {
        BluetoothShutterService(
            holdThreshold: .milliseconds(240),
            singleShotPulseDuration: .milliseconds(20),
            triggeredDisplayDuration: .milliseconds(50),
            stopwatchInterval: .milliseconds(50),
            observeAppLifecycle: false
        )
    }

    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting for test condition")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

// MARK: - Mock GATT & Deterministic Clock/Sleeper

@MainActor
private final class StrictShutterGATT: GATTClient {
    struct WriteRecord: Equatable {
        let characteristic: String
        let value: Data
    }

    var isLinkUp = true
    var hasShutter: Bool
    private(set) var writes: [WriteRecord] = []
    private(set) var busyCollisions = 0
    private var writeInFlight = false

    init(hasShutter: Bool) {
        self.hasShutter = hasShutter
    }

    func has(_ characteristic: String) async -> Bool {
        isLinkUp && hasShutter && FujiBLE.normalize(characteristic) == FujiBLE.normalize(FujiBLE.shutter)
    }

    func read(_ characteristic: String) async throws -> Data { throw FujiBLEError.unsupported("read") }

    func write(_ characteristic: String, _ value: Data) async throws {
        guard isLinkUp else { throw FujiBLEError.disconnected("link down") }
        if writeInFlight {
            busyCollisions += 1
            throw FujiBLEError.busy
        }
        writeInFlight = true
        defer { writeInFlight = false }
        writes.append(WriteRecord(characteristic: characteristic, value: value))
        await Task.yield()
    }

    func subscribe(_ characteristic: String) async -> Bool { false }
    func nextValue(_ characteristic: String, timeout: Duration) async -> Data? { nil }
    func drain(_ characteristic: String) async -> [Data] { [] }
}

@MainActor
private final class GatedShutterGATT: GATTClient {
    struct WriteRecord: Equatable {
        let characteristic: String
        let value: Data
    }

    var isLinkUp = true
    private(set) var writes: [WriteRecord] = []
    private(set) var busyCollisions = 0
    private(set) var inFlightWrite: CheckedContinuation<Void, Error>?

    func has(_ characteristic: String) async -> Bool {
        isLinkUp && FujiBLE.normalize(characteristic) == FujiBLE.normalize(FujiBLE.shutter)
    }

    func read(_ characteristic: String) async throws -> Data { throw FujiBLEError.unsupported("read") }

    func write(_ characteristic: String, _ value: Data) async throws {
        guard isLinkUp else { throw FujiBLEError.disconnected("link down") }
        if inFlightWrite != nil {
            busyCollisions += 1
            throw FujiBLEError.busy
        }
        writes.append(WriteRecord(characteristic: characteristic, value: value))
        try await withCheckedThrowingContinuation { continuation in
            inFlightWrite = continuation
        }
    }

    func completeCurrentWrite(_ result: Result<Void, Error>) {
        guard let continuation = inFlightWrite else { return }
        inFlightWrite = nil
        continuation.resume(with: result)
    }

    func subscribe(_ characteristic: String) async -> Bool { false }
    func nextValue(_ characteristic: String, timeout: Duration) async -> Data? { nil }
    func drain(_ characteristic: String) async -> [Data] { [] }
}

@MainActor
private final class TestClock {
    var now = Date(timeIntervalSince1970: 1_750_000_000)

    func advance(by seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }
}

@MainActor
private final class TestSleeper {
    private struct Waiter {
        let id: UUID
        let duration: Duration
        let continuation: CheckedContinuation<Void, Error>
    }

    private var waiters: [Waiter] = []
    var pending: [Duration] { waiters.map(\.duration) }

    func sleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(Waiter(id: id, duration: duration, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let index = self.waiters.firstIndex(where: { $0.id == id }) {
                    let removed = self.waiters.remove(at: index)
                    removed.continuation.resume(throwing: CancellationError())
                }
            }
        }
    }

    func resume(_ duration: Duration) throws {
        let index = try #require(waiters.firstIndex { $0.duration == duration })
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(returning: ())
    }

    func cancelAll() {
        let remaining = waiters
        waiters.removeAll()
        for waiter in remaining {
            waiter.continuation.resume(throwing: CancellationError())
        }
    }
}
