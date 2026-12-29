import CoreBluetooth
import Foundation
import FujiKit
import Testing
@testable import Koma

@MainActor
@Suite(.serialized)
struct CameraReconnectTests {
    private func cbError(_ code: CBError.Code) -> NSError {
        NSError(domain: CBErrorDomain, code: code.rawValue)
    }

    private func recovery(
        _ state: CameraConnectionState = .ready,
        error: Error = FujiBLEError.disconnected("test"),
        dropped: Bool = true,
        pairing: Bool = false,
        attempts: Int = 1
    ) -> GeotagCameraService.Recovery {
        GeotagCameraService.recovery(after: error, state: state, dropped: dropped,
                                     pairing: pairing, attempts: attempts)
    }

    @Test func dismissingTerminalFailureKeepsManualRecoveryUntilRetry() throws {
        let service = GeotagCameraService()
        service.applyDemoState(
            state: .connecting,
            pairedCamera: PairedCamera(identifier: UUID(), name: "X-E5", fujifilmVariant: .secure),
            lastAcknowledgedGeotag: nil, syncCount: 0, isActive: true
        )
        service.failed(FujiBLEError.staleBond("X-E5"))
        let cause = try #require(service.connectionError)
        #expect(service.requiresManualRetry)
        service.dismissConnectionError()
        #expect(service.isConnectionErrorDismissed)
        #expect(service.requiresManualRetry)
        #expect(service.state == .disconnected)
        service.showConnectionErrorDetails()
        #expect(!service.isConnectionErrorDismissed)
        #expect(service.connectionError == cause)
        service.dismissConnectionError()
        service.retryConnection()
        #expect(!service.requiresManualRetry)
        #expect(!service.isConnectionErrorDismissed)
        #expect(service.connectionError == nil)
    }

    @Test func savedCameraTransientFailuresAlwaysReconnect() {
        let raw = cbError(.peripheralDisconnected)
        #expect(GeotagCameraService.isTransientLinkError(raw))
        #expect(recovery(.ready, error: raw, dropped: true, attempts: 1) == .reconnect)
        #expect(recovery(.handshaking, error: raw, dropped: false, attempts: 1) == .reconnect)
        #expect(recovery(.handshaking, error: raw, dropped: false, attempts: 8) == .reconnect)
        #expect(recovery(.connecting, error: cbError(.connectionFailed), dropped: false, attempts: 4) == .reconnect)
        #expect(recovery(.handshaking, error: cbError(.connectionTimeout), dropped: false, attempts: 2) == .reconnect)
        #expect(recovery(.handshaking, error: FujiBLEError.disconnected("dropped"),
                         dropped: false, attempts: 3) == .reconnect)
        #expect(recovery(.handshaking, error: FujiBLEError.timeout("waiting for camera"),
                         dropped: false, attempts: 3) == .reconnect)
    }

    @Test func savedCameraEncryptionTimedOutRecovers() {
        let dropped = cbError(.peripheralDisconnected)
        let encryptionTimedOut = cbError(.encryptionTimedOut)
        #expect(GeotagCameraService.isTransientLinkError(encryptionTimedOut))
        #expect(recovery(.ready, error: dropped, dropped: true, attempts: 1) == .reconnect)
        #expect(recovery(.connecting, error: encryptionTimedOut, dropped: true, attempts: 2) == .reconnect)
        #expect(recovery(.connecting, error: encryptionTimedOut, dropped: false, attempts: 2) == .reconnect)
        #expect(recovery(.connecting, error: encryptionTimedOut, dropped: true, attempts: 3) == .reconnect)
        #expect(recovery(.connecting, error: encryptionTimedOut, dropped: false, attempts: 3) == .reconnect)
        #expect(recovery(.handshaking, error: encryptionTimedOut, dropped: false, attempts: 3) == .reconnect)
        #expect(recovery(.connecting, error: encryptionTimedOut, dropped: false,
                         pairing: true, attempts: 3) == .stop)
        let att = NSError(domain: CBATTErrorDomain, code: 15)
        #expect(recovery(.handshaking, error: att, dropped: false, attempts: 3) == .stop)
    }

    @Test func userPairingRemainsFinite() {
        let raw = cbError(.peripheralDisconnected)
        #expect(recovery(.connecting, error: raw, dropped: false, pairing: true, attempts: 1) == .retry)
        #expect(recovery(.handshaking, error: raw, dropped: true, pairing: true, attempts: 2) == .retry)
        #expect(recovery(.connecting, error: raw, dropped: false, pairing: true, attempts: 3) == .stop)
        #expect(recovery(.handshaking, error: FujiBLEError.disconnected("drop"), dropped: true,
                         pairing: true, attempts: 4) == .stop)
        #expect(recovery(.handshaking, error: FujiBLEError.pairingKeyMissing, dropped: false,
                         pairing: true, attempts: 1) == .stop)
    }

    @Test func staleBondAndTerminalErrorsStop() {
        let stale = cbError(.peerRemovedPairingInformation)
        #expect(FujiBLEFlows.isStaleBond(stale))
        #expect(recovery(.ready, error: stale, dropped: true, attempts: 1) == .stop)
        #expect(recovery(.handshaking, error: NSError(domain: CBATTErrorDomain, code: 14),
                         dropped: true, attempts: 2) == .stop)
        #expect(recovery(.ready, error: FujiBLEError.staleBond("X-E5"), dropped: true, attempts: 1) == .stop)
        #expect(recovery(.connecting, error: cbError(.tooManyLEPairedDevices), dropped: false, attempts: 1) == .stop)
        #expect(recovery(.connecting, error: cbError(.connectionLimitReached), dropped: true, attempts: 1) == .stop)
        #expect(recovery(.handshaking, error: cbError(.operationNotSupported), dropped: false, attempts: 1) == .stop)
        #expect(recovery(.handshaking, error: FujiBLEError.unsupported("no services"),
                         dropped: true, attempts: 1) == .stop)
        #expect(recovery(.handshaking, error: FujiBLEError.pairingKeyMissing, dropped: false, attempts: 1) == .stop)
        #expect(recovery(.handshaking, error: FujiBLEError.profileChanged, dropped: false, attempts: 1) == .stop)
        #expect(recovery(.ready, error: CancellationError(), dropped: true, attempts: 1) == .stop)
    }

    @Test func unknownCoreBluetoothCodesAreNotTransient() {
        let unknown = NSError(domain: CBErrorDomain, code: 999)
        #expect(!GeotagCameraService.isTransientLinkError(unknown))
        #expect(recovery(.ready, error: unknown, dropped: true, attempts: 1) == .stop)
    }

    @Test func repeatedPairingPendingFailuresStop() {
        #expect(FujiBLEFlows.isPairingPending(FujiBLEError.notPaired))
        #expect(recovery(.handshaking, error: FujiBLEError.notPaired, dropped: false, attempts: 1) == .reconnect)
        #expect(recovery(.handshaking, error: FujiBLEError.notPaired, dropped: false, attempts: 3) == .stop)
        let auth = NSError(domain: CBATTErrorDomain,
                           code: CBATTError.Code.insufficientAuthentication.rawValue)
        #expect(FujiBLEFlows.isPairingPending(auth))
        #expect(recovery(.ready, error: auth, dropped: true, attempts: 2) == .reconnect)
        #expect(recovery(.ready, error: auth, dropped: true, attempts: 3) == .stop)
    }

    private func expectBaselineConnectOptions(_ options: [String: Any]) {
        #expect(options.count == 1)
        #expect(options[CBConnectPeripheralOptionNotifyOnDisconnectionKey] as? Bool == true)
        #expect(options[CBConnectPeripheralOptionStartDelayKey] == nil)
    }

    @Test func immediateConnectOmitsStartDelayAndFirstFailureUsesSettleDelay() {
        expectBaselineConnectOptions(GeotagCameraService.connectOptions(startDelay: 0))
        #expect(GeotagCameraService.reconnectDelay(after: 1) == 5)
        let firstRetry = GeotagCameraService.connectOptions(
            startDelay: GeotagCameraService.reconnectDelay(after: 1)
        )
        #expect(firstRetry[CBConnectPeripheralOptionNotifyOnDisconnectionKey] as? Bool == true)
        #expect((firstRetry[CBConnectPeripheralOptionStartDelayKey] as? NSNumber)?.intValue == 5)
    }

    @Test func reconnectBackoffUsesBoundedWholeSecondStartDelay() {
        var previous = 0
        for attempt in 1...12 {
            let delay = GeotagCameraService.reconnectDelay(after: attempt)
            #expect(delay >= previous)
            #expect(delay >= 5)
            #expect(delay <= 30)
            previous = delay
        }
        #expect(GeotagCameraService.reconnectDelay(after: 1) == 5)
        #expect(GeotagCameraService.reconnectDelay(after: 2) == 8)
        #expect(GeotagCameraService.reconnectDelay(after: 3) == 15)
        #expect(GeotagCameraService.reconnectDelay(after: 99) == 30)

        let delayed = GeotagCameraService.connectOptions(startDelay: GeotagCameraService.reconnectDelay(after: 3))
        #expect(delayed[CBConnectPeripheralOptionNotifyOnDisconnectionKey] as? Bool == true)
        let delayNumber = delayed[CBConnectPeripheralOptionStartDelayKey] as? NSNumber
        #expect(delayNumber != nil)
        #expect(delayNumber?.intValue == 15)
        #expect(delayNumber?.doubleValue == 15)
        #expect(delayNumber.map { String(cString: $0.objCType) }
                == String(cString: NSNumber(value: 15).objCType))

        let capped = GeotagCameraService.connectOptions(startDelay: GeotagCameraService.reconnectDelay(after: 99))
        let cappedNumber = capped[CBConnectPeripheralOptionStartDelayKey] as? NSNumber
        #expect(capped[CBConnectPeripheralOptionNotifyOnDisconnectionKey] as? Bool == true)
        #expect(cappedNumber?.intValue == 30)
        #expect(cappedNumber.map { String(cString: $0.objCType) }
                == String(cString: NSNumber(value: 30).objCType))
    }

    @Test func stabilityWindowPreservesBackoffAcrossShortDropsAndResetsAfterStableRun() {
        let base = Date(timeIntervalSince1970: 2000)
        // Unregistered drop escalates failure count
        #expect(GeotagCameraService.nextFailureCount(currentAttempts: 1, registeredAt: nil, now: base) == 2)
        // Short-lived registrations (0.28s, 2.03s, 11.21s < 15s) do NOT reset backoff
        #expect(GeotagCameraService.nextFailureCount(
            currentAttempts: 2, registeredAt: base, now: base.addingTimeInterval(0.28)
        ) == 3)
        #expect(GeotagCameraService.nextFailureCount(
            currentAttempts: 2, registeredAt: base, now: base.addingTimeInterval(2.03)
        ) == 3)
        #expect(GeotagCameraService.nextFailureCount(
            currentAttempts: 3, registeredAt: base, now: base.addingTimeInterval(11.21)
        ) == 4)
        // Stable registration (>= 15s, including long background suspension) resets to first step
        #expect(GeotagCameraService.nextFailureCount(
            currentAttempts: 4, registeredAt: base, now: base.addingTimeInterval(15.0)
        ) == 1)
        #expect(GeotagCameraService.nextFailureCount(
            currentAttempts: 5, registeredAt: base, now: base.addingTimeInterval(3600)
        ) == 1)
    }

    @Test func invalidParametersFallbackOnlyEligibleForDelayedSavedConnect() {
        let invalid = cbError(.invalidParameters)
        #expect(GeotagCameraService.shouldFallbackWithoutStartDelay(
            error: invalid, startDelay: 4, pairing: false, fallbackUsed: false
        ))
        #expect(!GeotagCameraService.shouldFallbackWithoutStartDelay(
            error: invalid, startDelay: 0, pairing: false, fallbackUsed: false
        ))
        #expect(!GeotagCameraService.shouldFallbackWithoutStartDelay(
            error: invalid, startDelay: 4, pairing: false, fallbackUsed: true
        ))
        #expect(!GeotagCameraService.shouldFallbackWithoutStartDelay(
            error: invalid, startDelay: 4, pairing: true, fallbackUsed: false
        ))
        #expect(!GeotagCameraService.shouldFallbackWithoutStartDelay(
            error: cbError(.connectionFailed), startDelay: 4, pairing: false, fallbackUsed: false
        ))
        let gatt = NSError(domain: CBATTErrorDomain, code: 1)
        #expect(!GeotagCameraService.shouldFallbackWithoutStartDelay(
            error: gatt, startDelay: 4, pairing: false, fallbackUsed: false
        ))
        let foreign = NSError(domain: "KomaTests", code: 1)
        #expect(!GeotagCameraService.shouldFallbackWithoutStartDelay(
            error: foreign, startDelay: 4, pairing: false, fallbackUsed: false
        ))
    }

    @Test func repeatedInvalidParametersImmediateFailureIsTerminal() {
        let invalid = cbError(.invalidParameters)
        #expect(!GeotagCameraService.isTransientLinkError(invalid))
        #expect(recovery(.connecting, error: invalid, dropped: false, attempts: 1) == .stop)
        #expect(recovery(.connecting, error: invalid, dropped: true, attempts: 2) == .stop)
        #expect(recovery(.connecting, error: invalid, dropped: false, attempts: 9) == .stop)
        #expect(recovery(.connecting, error: invalid, dropped: false, pairing: true, attempts: 1) == .stop)
        #expect(!GeotagCameraService.shouldFallbackWithoutStartDelay(
            error: invalid, startDelay: 0, pairing: false, fallbackUsed: true
        ))
        #expect(!GeotagCameraService.shouldFallbackWithoutStartDelay(
            error: invalid, startDelay: 0, pairing: false, fallbackUsed: false
        ))
    }

    @Test func retryBackoffForPairingIsMonotonicAndCapped() {
        var previous = Duration.zero
        for attempt in 1...12 {
            let delay = GeotagCameraService.retryDelay(after: attempt)
            #expect(delay >= previous)
            #expect(delay <= .seconds(30))
            previous = delay
        }
        #expect(GeotagCameraService.retryDelay(after: 1) == .seconds(2))
        #expect(GeotagCameraService.retryDelay(after: 5) == .seconds(30))
        #expect(GeotagCameraService.retryDelay(after: 99) == .seconds(30))
    }

    @Test func autoRecoveryKeepsStableBusyState() {
        let saved = GeotagCameraService.stateForRetry(pairing: false, active: true)
        let pairing = GeotagCameraService.stateForRetry(pairing: true, active: true)
        let paused = GeotagCameraService.stateForRetry(pairing: false, active: false)
        #expect(saved == .connecting)
        #expect(pairing == .connecting)
        #expect(paused == .paused)
        #expect(saved != .ready && saved != .disconnected && saved != .handshaking)
    }

    @Test func savedCameraFailureStaysConnectingWithoutTouchingStore() {
        let service = GeotagCameraService()
        service.applyDemoState(state: .handshaking,
                               pairedCamera: PairedCamera(identifier: UUID(), name: "X-E5"),
                               lastAcknowledgedGeotag: nil, syncCount: 0, isActive: true)
        service.failed(cbError(.peripheralDisconnected))
        #expect(service.state == .connecting)
        #expect(service.state != .ready)
    }

    @Test func restorationAdoptsPairedPeripheralWithoutReissuingConnect() {
        #expect(GeotagCameraService.restorationAction(for: .connected, matchesPaired: true,
                                                      active: true, alreadyAdopted: false) == .discover)
        #expect(GeotagCameraService.restorationAction(for: .connecting, matchesPaired: true,
                                                      active: true, alreadyAdopted: false) == .awaitingConnection)
        #expect(GeotagCameraService.restorationAction(for: .disconnected, matchesPaired: true,
                                                      active: true, alreadyAdopted: false) == .reconnect)
        #expect(GeotagCameraService.restorationAction(for: .disconnecting, matchesPaired: true,
                                                      active: true, alreadyAdopted: false) == .reconnect)
        #expect(GeotagCameraService.restorationAction(for: .connected, matchesPaired: false,
                                                      active: true, alreadyAdopted: false) == .cancel)
        #expect(GeotagCameraService.restorationAction(for: .connected, matchesPaired: true,
                                                      active: false, alreadyAdopted: false) == .cancel)
        #expect(GeotagCameraService.restorationAction(for: .connected, matchesPaired: true,
                                                      active: true, alreadyAdopted: true) == .cancel)
    }

    @Test func diagnosticFormattingSanitizesErrorsAndElapsedTime() {
        #expect(GeotagCameraService.diagnosticErrorSummary(nil) == "none")
        #expect(GeotagCameraService.diagnosticErrorSummary(cbError(.peripheralDisconnected)) == "CBErrorDomain#7")
        #expect(GeotagCameraService.diagnosticErrorSummary(cbError(.encryptionTimedOut)) == "CBErrorDomain#15")
        #expect(GeotagCameraService.diagnosticErrorSummary(NSError(domain: CBATTErrorDomain, code: 15)) == "CBATTErrorDomain#15")
        let base = Date(timeIntervalSince1970: 1000)
        #expect(GeotagCameraService.elapsedSecondsString(since: nil, now: base) == "-")
        #expect(GeotagCameraService.elapsedSecondsString(since: base, now: base.addingTimeInterval(2.345)) == "2.35s")
    }

    @Test func failureLogsDiagnosticRecoveryDecision() {
        let service = GeotagCameraService()
        var logs: [String] = []
        service.onLog = { logs.append($0) }
        service.applyDemoState(state: .ready,
                               pairedCamera: PairedCamera(identifier: UUID(), name: "X-E5"),
                               lastAcknowledgedGeotag: nil, syncCount: 0, isActive: true)
        service.failed(cbError(.encryptionTimedOut), dropped: true)
        #expect(logs.contains { $0.contains("CBErrorDomain#15") && $0.contains("reconnect(5s)") })
    }
}
