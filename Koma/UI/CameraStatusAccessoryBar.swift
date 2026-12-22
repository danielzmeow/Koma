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
            return String(localized: "Tap Transfer to browse")
        case .failed, .idle:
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
                if let error = model.camera.connectionError { return error }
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
        if transfer.wifiPhase.isConnected || bleReady { return .komaActive }
        switch bleState {
        case .bluetoothOff, .unauthorized: return .komaAlert
        case .searching, .connecting, .handshaking, .disconnected: return .komaWaiting
        default: return .secondary.opacity(0.5)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            leadingGlyph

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

            trailingControl
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .frame(height: 48)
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
            if bleReady {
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
