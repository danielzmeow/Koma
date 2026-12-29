//
//  CameraStatusAccessoryBar.swift
//  Koma
//
//  Persistent iOS 26+ UITabAccessory (media-player slot above the Tab Bar)
//  showing live Fujifilm BLE / Wi-Fi / USB-C connection status, rolling text
//  transitions (.contentTransition(.numericText())), import progress, and
//  contextual quick actions across all 4 tabs.
//

import FujiKit
import SwiftUI

struct CameraStatusAccessoryBar: View {
    @EnvironmentObject private var model: AppModel
    @Binding var selection: KomaTab
    let onOpenManualWifi: () -> Void
    let onOpenPairing: () -> Void

    private var paired: PairedCamera? { model.camera.pairedCamera }
    private var bleState: CameraConnectionState { model.camera.state }
    private var transfer: PhotoTransferService { model.transfer }
    private var bleReady: Bool { bleState == .ready }

    private var modelTitle: String {
        if let reported = model.camera.reportedModel, !reported.isEmpty {
            return CameraAssetCatalog.modelTitle(forCameraNamed: reported)
        }
        if let paired {
            return CameraAssetCatalog.modelTitle(for: paired)
        }
        return "Fujifilm"
    }

    private var primaryLine: String {
        if transfer.isImporting {
            return String(localized: "Importing…")
        }
        switch transfer.wifiPhase {
        case .connectingUSB:
            return String(localized: "Waiting for USB-C…")
        case .wakingBLE:
            return String(localized: "\(modelTitle) · Waking Wi-Fi…")
        case .joiningWifi(let ssid):
            return String(localized: "Joining \(ssid)…")
        case .connectingPTP:
            return String(localized: "Opening Gallery…")
        case .connected(let camName, let count):
            let clean = CameraAssetCatalog.modelTitle(forCameraNamed: camName)
            return String(localized: "\(clean) · \(count) items")
        case .failed:
            return String(localized: "\(modelTitle) · Retry")
        case .idle:
            guard paired != nil else { return String(localized: "No Camera Paired") }
            switch bleState {
            case .ready:
                if selection != .transfer, !model.camera.geotagAvailable, !model.isDemoMode {
                    return String(localized: "GPS unavailable")
                }
                return selection == .transfer
                    ? String(localized: "\(modelTitle) · Wi-Fi Ready")
                    : "\(modelTitle) · \(model.gpsQuality().label)"
            case .searching, .connecting:
                return String(localized: "\(modelTitle) · Searching")
            case .handshaking:
                return String(localized: "\(modelTitle) · Connecting")
            case .disconnected:
                if model.camera.requiresManualRetry { return String(localized: "Connection Interrupted") }
                return String(localized: "\(modelTitle) · Away")
            case .paused:
                return String(localized: "\(modelTitle) · Paused")
            case .bluetoothOff:
                return String(localized: "Bluetooth Off")
            case .unauthorized:
                return String(localized: "Bluetooth Blocked")
            case .noCamera:
                return String(localized: "No Camera Paired")
            }
        }
    }

    private var secondaryLine: String {
        if transfer.isImporting {
            return transfer.currentFileLabel ?? transfer.statusMessage ?? String(localized: "Importing…")
        }
        switch transfer.wifiPhase {
        case .connectingUSB:
            return String(localized: "USB CARD READER mode")
        case .wakingBLE:
            return String(localized: "BLE handshake")
        case .joiningWifi:
            return String(localized: "Camera hotspot")
        case .connectingPTP:
            return String(localized: "PTP/IP session")
        case .connected:
            return String(localized: "Tap to open gallery")
        case .failed(let reason):
            return reason.isEmpty ? String(localized: "Tap Retry to reconnect") : reason
        case .idle:
            if paired == nil {
                return String(localized: "Pair a camera to begin")
            }
            if bleReady {
                if !model.camera.geotagAvailable, !model.isDemoMode { return paired?.connectionDescription ?? "" }
                if let place = model.location.placeName, !place.isEmpty {
                    return place
                }
                return String(localized: "Sending coordinates to camera")
            }
            if bleState == .disconnected {
                if model.camera.requiresManualRetry {
                    if selection == .transfer { return String(localized: "Join camera Wi-Fi manually") }
                    return model.camera.isConnectionErrorDismissed
                        ? String(localized: "Tap Retry to reconnect")
                        : model.camera.connectionError ?? ""
                }
                return String(localized: "Will reconnect automatically when in range")
            }
            if bleState == .paused {
                return String(localized: "Koma is off")
            }
            return String(localized: "Turn the camera on and keep it nearby")
        }
    }

    private var statusColor: Color {
        if transfer.isImporting || transfer.wifiPhase.isBusy { return .komaWaiting }
        if case .failed = transfer.wifiPhase { return .komaAlert }
        if transfer.wifiPhase.isConnected { return .komaActive }
        if model.camera.requiresManualRetry { return .komaAlert }
        if bleReady {
            return selection == .transfer || model.camera.geotagAvailable || model.isDemoMode ? .komaActive : .komaWaiting
        }
        switch bleState {
        case .bluetoothOff, .unauthorized: return .komaAlert
        case .searching, .connecting, .handshaking, .disconnected: return .komaWaiting
        default: return .secondary.opacity(0.5)
        }
    }

    private var showsLocalSelectionControls: Bool {
        selection == .transfer && transfer.isSelectingLocal
    }

    var body: some View {
        Group {
            if showsLocalSelectionControls {
                localSelectionAccessoryContent
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                cameraStatusAccessoryContent
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: showsLocalSelectionControls)
    }

    private var localSelectionAccessoryContent: some View {
        let selectedFrames = transfer.selectedLocalFrames
        let exportable = selectedFrames.map(\.primary).filter(\.canSaveToPhotos)
        let shareURLs = selectedFrames.map(\.primary.url)
        let canSave = !exportable.isEmpty && !transfer.isSavingLocal
        let canAct = !selectedFrames.isEmpty && !transfer.isSavingLocal
        let rawOnly = !selectedFrames.isEmpty && exportable.isEmpty

        return HStack(spacing: 6) {
            ShareLink(items: shareURLs) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(canAct ? Color.primary : Color.secondary)
                    .frame(width: 42, height: 42)
                    .background(Color.komaSubtleFill, in: Circle())
                    .opacity(canAct ? 1 : 0.35)
            }
            .buttonStyle(.plain)
            .disabled(!canAct)
            .accessibilityLabel("Share")

            Button {
                transfer.onSaveSelectedLocal?()
            } label: {
                Group {
                    if rawOnly {
                        Text("RAW files stay in Koma.")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    } else {
                        Label(
                            exportable.isEmpty
                                ? String(localized: "Save to Photos")
                                : String(localized: "Save \(exportable.count) to Photos"),
                            systemImage: "square.and.arrow.down"
                        )
                        .font(.system(size: 14, weight: .semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(Color.komaPrimaryButtonFg)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(
                    rawOnly ? Color.komaSubtleFill : Color.komaPrimaryButtonBg,
                    in: Capsule()
                )
                .opacity(rawOnly ? 1 : (canSave ? 1 : 0.32))
            }
            .buttonStyle(.plain)
            .disabled(!canSave)
            .accessibilityValue(Text("\(selectedFrames.count) selected"))

            Button {
                transfer.onDeleteSelectedLocal?()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(canAct ? Color.komaAlert : Color.secondary)
                    .frame(width: 42, height: 42)
                    .background(Color.komaSubtleFill, in: Circle())
                    .opacity(canAct ? 1 : 0.35)
            }
            .buttonStyle(.plain)
            .disabled(!canAct)
            .accessibilityLabel("Delete from Koma")
        }
        .padding(.horizontal, 4)
        .animation(.smooth(duration: 0.2), value: selectedFrames.count)
    }

    private var statusTextStack: some View {
        VStack(alignment: .leading, spacing: 1) {
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                Text(primaryLine)
            }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .contentTransition(.numericText())
                .animation(.smooth(duration: 0.28), value: primaryLine)

            Text(secondaryLine)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .contentTransition(.numericText())
                .animation(.smooth(duration: 0.28), value: secondaryLine)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cameraStatusAccessoryContent: some View {
        HStack(spacing: 10) {
            if transfer.wifiPhase.isConnected {
                Button {
                    selection = .transfer
                    transfer.requestOpenGallery()
                } label: {
                    HStack(spacing: 10) {
                        leadingGlyph
                        statusTextStack
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                leadingGlyph
                statusTextStack
            }

            trailingControl
        }
        .padding(.horizontal, 16)
        .overlay(alignment: .bottom) {
            if transfer.isImporting {
                GeometryReader { geo in
                    Rectangle()
                        .fill(Color.komaActive)
                        .frame(width: max(12, geo.size.width * transfer.downloadProgress), height: 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .frame(height: 2)
                .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var leadingGlyph: some View {
        ZStack {
            if transfer.isImporting {
                ProgressView()
                    .controlSize(.mini)
            } else {
                switch transfer.wifiPhase {
                case .connectingUSB:
                    Image(systemName: "cable.connector")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.komaWaiting)
                        .symbolEffect(.pulse, isActive: true)
                case .wakingBLE, .joiningWifi, .connectingPTP:
                    Image(systemName: "wifi")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.komaWaiting)
                        .symbolEffect(.pulse, isActive: true)
                default:
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                }
            }
        }
        .frame(width: 18, height: 18)
    }

    private func retryButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("Retry")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.komaPrimaryButtonFg)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Color.komaPrimaryButtonBg, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var trailingControl: some View {
        if transfer.isImporting {
            Button {
                transfer.cancelActiveOperation()
            } label: {
                Text(String(localized: "Stop"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.komaAlert)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .komaGlassCapsule(tint: Color.komaAlert, interactive: true)
            }
            .buttonStyle(.plain)
        } else if transfer.wifiPhase.isBusy {
            Button {
                transfer.disconnectCamera()
            } label: {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text(String(localized: "Stop"))
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .komaGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
        } else if transfer.wifiPhase.isConnected {
            Button {
                transfer.disconnectCamera()
            } label: {
                Text(String(localized: "End"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.komaAlert)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .komaGlassCapsule(tint: Color.komaAlert, interactive: true)
            }
            .buttonStyle(.plain)
        } else if case .failed = transfer.wifiPhase {
            retryButton {
                selection = .transfer
                switch transfer.failedConnectionMethod {
                case .usb:
                    transfer.selectedRoute = .usb
                    transfer.connectUSB()
                case .bluetooth where model.camera.canWakeWifi:
                    transfer.selectedRoute = .wifi
                    model.startWifiTransfer(skipBLEWake: false)
                case .manualWifi, .bluetooth:
                    onOpenManualWifi()
                case nil:
                    break
                }
            }
        } else if model.camera.requiresManualRetry && selection != .transfer {
            retryButton { model.retryCameraConnection() }
        } else if paired == nil {
            Button(action: onOpenPairing) {
                Text(String(localized: "Pair"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.komaPrimaryButtonFg)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Color.komaPrimaryButtonBg, in: Capsule())
            }
            .buttonStyle(.plain)
        } else if selection == .transfer {
            if model.camera.canWakeWifi {
                Button {
                    transfer.selectedRoute = .wifi
                    model.startWifiTransfer(skipBLEWake: false)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 10.5, weight: .bold))
                        Text(String(localized: "Pull"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(Color.komaPrimaryButtonFg)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Color.komaPrimaryButtonBg, in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Button(action: onOpenManualWifi) {
                    HStack(spacing: 4) {
                        Image(systemName: "wifi")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(String(localized: "Join"))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .komaGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
            }
        } else {
            HStack(spacing: 7) {
                if bleState == .ready || bleState == .handshaking || bleState == .connecting || bleState == .searching {
                    BluetoothGlyph(size: 11.5)
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "antenna.radiowaves.left.and.right.slash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(bleState == .disconnected ? Color.komaWaiting : Color.secondary)
                }
                if let paired, paired.fujifilmVariant != .basic {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(bleReady ? Color.komaActive : Color.secondary.opacity(0.55))
                }
            }
            .padding(.trailing, 2)
        }
    }
}
