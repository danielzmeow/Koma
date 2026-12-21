//
//  HomeView.swift
//  Koma
//
//  The "Camera" tab: Fujifilm camera showcase stage, live BLE status pill,
//  quick Wi-Fi transfer jump, and bottom-anchored 1:1 Square Hero Map Card.
//

import CoreLocation
import MapKit
import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @Binding var selection: KomaTab

    @State private var showingPairing = false
    @State private var showingMapDetail = false

    private var paired: PairedCamera? { model.camera.pairedCamera }
    private var state: CameraConnectionState { model.camera.state }

    var body: some View {
        ZStack {
            KomaBackground()

            VStack(spacing: 12) {
                header
                    .padding(.top, 10)

                Spacer(minLength: 4)

                CameraModelStageView(
                    pairedCamera: paired,
                    state: state,
                    accentTint: status.tint
                )

                if paired != nil {
                    quickActionStrip
                }

                Spacer(minLength: 6)

                if let banner = permissionBanner {
                    banner
                }

                heroGeoArea
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .sheet(isPresented: $showingPairing) { PairingView() }
        .sheet(isPresented: $showingMapDetail) {
            if let loc = model.location.location {
                GeoMapDetailView(
                    location: loc,
                    placeName: model.location.placeName,
                    cameraName: paired?.displayName,
                    isLive: state == .ready
                )
            }
        }
    }

    // MARK: Top Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if let paired {
                    BrandWordmarkView(size: 11)

                    Text(CameraAssetCatalog.modelTitle(for: paired))
                        .font(.system(size: 28, weight: .bold))
                        .tracking(-0.4)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                } else {
                    Text("Koma")
                        .font(.system(size: 30, weight: .bold))
                        .tracking(-0.5)
                        .foregroundStyle(.primary)
                }
            }

            Spacer(minLength: 8)

            statusAndLinkPill
        }
    }

    @ViewBuilder
    private var statusAndLinkPill: some View {
        if let paired {
            VStack(alignment: .center, spacing: 5) {
                HStack(spacing: 7) {
                    statusDot
                    Text(status.shortTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                }

                HStack(spacing: 8) {
                    if bluetoothActive {
                        BluetoothGlyph(size: 12.5)
                            .foregroundStyle(Color.primary.opacity(0.75))
                            .accessibilityLabel("Bluetooth active")
                    } else {
                        Image(systemName: "antenna.radiowaves.left.and.right.slash")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(state == .disconnected ? Color.komaWaiting : Color.secondary)
                            .accessibilityLabel("Bluetooth disconnected")
                    }

                    if paired.fujifilmVariant != .basic {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(state == .ready ? Color.komaActive : Color.secondary.opacity(0.6))
                            .accessibilityLabel("Secure BLE link")
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                state == .disconnected ? Color.komaWaiting.opacity(0.12) : Color.komaSurface,
                in: RoundedRectangle(cornerRadius: 15, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(
                    (state == .ready || state == .disconnected) ? status.tint.opacity(0.42) : Color.komaHairline,
                    lineWidth: 1
                )
            )
            .animation(.easeInOut(duration: 0.2), value: status.shortTitle)
        } else {
            HStack(spacing: 7) {
                statusDot
                Text(status.shortTitle)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Color.komaSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.komaHairline, lineWidth: 1))
        }
    }

    private var quickActionStrip: some View {
        HStack(spacing: 10) {
            Button {
                selection = .transfer
                if state == .ready, !model.transfer.wifiPhase.isConnected, !model.transfer.wifiPhase.isBusy {
                    model.startWifiTransfer()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "wifi")
                        .font(.caption.weight(.semibold))
                    Text("Transfer Photos")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.komaSurface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(Color.komaHairline, lineWidth: 1)
                )
            }
            .buttonStyle(CardPressStyle())

            Button {
                selection = .studio
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "film.stack")
                        .font(.caption.weight(.semibold))
                    Text("Studio & Recipes")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.komaSurface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(Color.komaHairline, lineWidth: 1)
                )
            }
            .buttonStyle(CardPressStyle())
        }
    }

    private var bluetoothActive: Bool {
        switch state {
        case .ready, .handshaking, .connecting, .searching:
            return true
        default:
            return false
        }
    }

    @ViewBuilder
    private var statusDot: some View {
        if state == .ready || state == .searching || state == .connecting || state == .handshaking {
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                let dim = Int(ctx.date.timeIntervalSince1970) % 2 == 1
                Circle()
                    .fill(status.tint)
                    .frame(width: 8, height: 8)
                    .opacity(dim ? 0.4 : 1)
                    .animation(.easeInOut(duration: 0.55), value: dim)
            }
        } else {
            Circle()
                .fill(status.tint)
                .frame(width: 8, height: 8)
        }
    }

    // MARK: On-demand GPS permission banner

    private var permissionBanner: AnyView? {
        guard paired != nil,
              state != .paused,
              model.location.authorization != .authorizedAlways else {
            return nil
        }

        let isDenied = model.location.authorization == .denied
            || model.location.authorization == .restricted

        return AnyView(
            Button(action: handleLocationTap) {
                HStack(spacing: 10) {
                    Image(systemName: "location.slash.fill")
                        .font(.subheadline)
                        .foregroundStyle(Color.komaWaiting)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(isDenied ? "Location Access Needed" : "Enable Always Location")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Required for background EXIF geotagging")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.komaWaiting.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.komaWaiting.opacity(0.28), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
        )
    }

    // MARK: Bottom-Anchored Hero Geo Area

    @ViewBuilder
    private var heroGeoArea: some View {
        if paired == nil {
            unpairedPanel
        } else {
            switch state {
            case .ready:
                liveHeroSquareMapCard
            case .disconnected:
                standbySquareCard
            case .searching, .connecting, .handshaking:
                connectingCard
            case .paused:
                pausedCard
            case .bluetoothOff, .unauthorized:
                bluetoothIssueCard
            case .noCamera:
                unpairedPanel
            }
        }
    }

    private var unpairedPanel: some View {
        Button { showingPairing = true } label: {
            Label("Pair a Fujifilm Camera", systemImage: "plus.circle.fill")
        }
        .buttonStyle(PrimaryButtonStyle())
    }

    @ViewBuilder
    private var liveHeroSquareMapCard: some View {
        if let loc = model.location.location {
            Button {
                showingMapDetail = true
            } label: {
                SquareMapHeroShell(
                    coordinate: loc.coordinate,
                    accuracy: loc.horizontalAccuracy,
                    accentTint: Color.komaActive,
                    isMuted: false,
                    offlineBannerText: nil
                ) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "mappin.and.ellipse")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.komaActive)
                            Text(model.location.placeName ?? "Acquiring place…")
                                .font(.system(size: 19, weight: .bold))
                                .tracking(-0.2)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                            Spacer(minLength: 6)
                            compactFreshness(loc, isOffline: false)
                        }

                        telemetryGrid(loc, dimmed: false)
                    }
                }
            }
            .buttonStyle(CardPressStyle())
            .accessibilityHint("Opens full-screen interactive map")
        } else {
            HStack(spacing: 12) {
                ProgressView()
                Text("Acquiring GPS fix…")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .komaCard(cornerRadius: 22, padding: 16)
        }
    }

    @ViewBuilder
    private var standbySquareCard: some View {
        if let loc = model.location.location {
            Button {
                showingMapDetail = true
            } label: {
                SquareMapHeroShell(
                    coordinate: loc.coordinate,
                    accuracy: loc.horizontalAccuracy,
                    accentTint: Color.komaWaiting,
                    isMuted: true,
                    offlineBannerText: "Camera Away · Last Location"
                ) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "mappin.slash")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Color.komaWaiting)
                            Text(model.location.placeName ?? Self.compactCoord(loc.coordinate))
                                .font(.system(size: 19, weight: .bold))
                                .tracking(-0.2)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                            Spacer(minLength: 6)
                            compactFreshness(loc, isOffline: true)
                        }

                        telemetryGrid(loc, dimmed: true)
                    }
                }
            }
            .buttonStyle(CardPressStyle())
            .accessibilityHint("Opens last tagged position on full-screen map")
        } else {
            HStack(spacing: 12) {
                Image(systemName: "antenna.radiowaves.left.and.right.slash")
                    .font(.title3)
                    .foregroundStyle(Color.komaWaiting)
                Text("Camera Away")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(18)
            .background(Color.komaWaiting.opacity(0.10), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.komaWaiting.opacity(0.32), lineWidth: 1)
            )
        }
    }

    private var connectingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(Color.komaWaiting)
            Text(state == .handshaking ? "Connecting…" : "Looking for Camera…")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
        }
        .komaCard(cornerRadius: 20, padding: 16)
    }

    private var pausedCard: some View {
        Button {
            model.setBackgroundActive(true)
        } label: {
            Text("Resume Koma")
        }
        .buttonStyle(PrimaryButtonStyle())
    }

    private var bluetoothIssueCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: state == .bluetoothOff
                      ? "antenna.radiowaves.left.and.right.slash"
                      : "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.komaAlert)
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(status.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if state == .unauthorized {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Text("Open Settings")
                }
                .buttonStyle(GlassButtonStyle(prominent: false))
            }
        }
        .komaCard(cornerRadius: 20, padding: 16)
    }

    // MARK: Telemetry helpers

    private func telemetryGrid(_ loc: CLLocation, dimmed: Bool) -> some View {
        HStack(spacing: 0) {
            telemetryCell(
                label: "LAT",
                value: Self.coordText(loc.coordinate.latitude, pos: "N", neg: "S"),
                dimmed: dimmed
            )
            Rectangle().fill(Color.komaHairline).frame(width: 1, height: 34)
            telemetryCell(
                label: "LON",
                value: Self.coordText(loc.coordinate.longitude, pos: "E", neg: "W"),
                dimmed: dimmed
            )
            Rectangle().fill(Color.komaHairline).frame(width: 1, height: 34)
            telemetryCell(
                label: "ALT",
                value: "\(Int(loc.altitude.rounded())) m",
                dimmed: dimmed,
                maxWidth: 74
            )
        }
        .padding(.vertical, 11)
        .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private func telemetryCell(
        label: String,
        value: String,
        dimmed: Bool,
        maxWidth: CGFloat? = .infinity
    ) -> some View {
        VStack(spacing: 3) {
            Text(label)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 14.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(dimmed ? Color.primary.opacity(0.68) : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
        }
        .frame(maxWidth: maxWidth)
        .padding(.horizontal, 6)
    }

    private func compactFreshness(_ loc: CLLocation, isOffline: Bool) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let age = max(0, ctx.date.timeIntervalSince(loc.timestamp))
            let fresh = !isOffline && age < 8
            let blink = Int(ctx.date.timeIntervalSince1970) % 2 == 0
            HStack(spacing: 5) {
                Circle()
                    .fill(fresh ? Color.komaActive : Color.komaWaiting)
                    .frame(width: 7, height: 7)
                    .opacity(fresh && !blink ? 0.35 : 1)
                Text(Self.shortAge(age))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(isOffline ? Color.komaWaiting : Color.secondary)
            }
        }
    }

    private static func coordText(_ value: Double, pos: String, neg: String) -> String {
        String(format: "%.5f°%@", abs(value), value >= 0 ? pos : neg)
    }

    private static func compactCoord(_ coord: CLLocationCoordinate2D) -> String {
        String(format: "%.4f, %.4f", coord.latitude, coord.longitude)
    }

    private static func shortAge(_ age: TimeInterval) -> String {
        if age < 2 { return "Live" }
        if age < 60 { return "\(Int(age))s ago" }
        if age < 3600 { return "\(Int(age / 60))m ago" }
        return "\(Int(age / 3600))h ago"
    }

    private func handleLocationTap() {
        switch model.location.authorization {
        case .denied, .restricted:
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        default:
            model.requestLocationPermission()
        }
    }

    private var status: StatusPresentation {
        StatusPresentation(state, hasCamera: paired != nil)
    }
}

// MARK: - 1:1 Square Tappable Hero Map Shell

private struct SquareMapHeroShell<HUDContent: View>: View {
    let coordinate: CLLocationCoordinate2D
    let accuracy: CLLocationDistance
    let accentTint: Color
    let isMuted: Bool
    let offlineBannerText: String?
    @ViewBuilder let hudContent: () -> HUDContent

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

        VStack(spacing: 0) {
            ZStack {
                mapContent
                    .saturation(isMuted ? 0.18 : 0.92)
                    .allowsHitTesting(false)

                if isMuted {
                    Color.komaCanvas.opacity(0.22)
                        .allowsHitTesting(false)
                }

                ZStack {
                    Circle()
                        .fill(accentTint.opacity(isMuted ? 0.18 : 0.24))
                        .frame(width: 38, height: 38)
                    Circle()
                        .fill(accentTint)
                        .frame(width: 12, height: 12)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 2.2))
                        .shadow(color: Color.black.opacity(0.28), radius: 5, y: 2)
                }

                VStack {
                    HStack(spacing: 6) {
                        if let offlineBannerText {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11, weight: .bold))
                                Text(offlineBannerText)
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(Color.komaWaiting, in: Capsule())
                            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                        } else {
                            mapBadge("WGS-84")
                            if accuracy > 0 {
                                mapBadge("±\(Int(accuracy.rounded())) m")
                            }
                        }

                        Spacer()

                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 28, height: 28)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(Color.komaHairline, lineWidth: 0.6))
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 12)

                    Spacer()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(isMuted ? Color.komaWaiting.opacity(0.32) : Color.komaHairline)
                .frame(height: 1)

            hudContent()
                .padding(.horizontal, 16)
                .padding(.vertical, 15)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.komaSurface)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                isMuted ? Color.komaWaiting.opacity(0.45) : Color.komaHairline,
                lineWidth: isMuted ? 1.25 : 1
            )
        )
        .shadow(color: Color.black.opacity(0.08), radius: 16, y: 6)
    }

    @ViewBuilder
    private var mapContent: some View {
        let region = MKCoordinateRegion(
            center: coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.0042, longitudeDelta: 0.0042)
        )
        Map(initialPosition: .region(region), interactionModes: [])
            .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
            .id("\(Int((coordinate.latitude * 1000).rounded()))_\(Int((coordinate.longitude * 1000).rounded()))")
    }

    private func mapBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.komaHairline, lineWidth: 0.6))
    }
}

private struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

private struct StatusPresentation {
    let title: String
    let shortTitle: String
    let detail: String
    let tint: Color

    init(_ state: CameraConnectionState, hasCamera: Bool) {
        switch state {
        case .ready:
            title = "Tagging Photos"
            shortTitle = "Tagging"
            detail = "Writing GPS into every shot"
            tint = .komaActive
        case .searching, .connecting:
            title = "Looking for Camera"
            shortTitle = "Searching"
            detail = "Turn the camera on and keep it nearby"
            tint = .komaWaiting
        case .handshaking:
            title = "Connecting"
            shortTitle = "Connecting"
            detail = "Negotiating with the camera…"
            tint = .komaWaiting
        case .disconnected:
            title = "Camera Away"
            shortTitle = "Away"
            detail = "Will reconnect automatically when in range"
            tint = .komaWaiting
        case .paused:
            title = "Paused"
            shortTitle = "Paused"
            detail = "Koma is off"
            tint = Color(white: 0.50)
        case .bluetoothOff:
            title = "Bluetooth Off"
            shortTitle = "BT Off"
            detail = "Turn on Bluetooth in Control Center to connect"
            tint = .komaAlert
        case .unauthorized:
            title = "Bluetooth Blocked"
            shortTitle = "Blocked"
            detail = "Allow Bluetooth access for Koma in Settings"
            tint = .komaAlert
        case .noCamera:
            title = hasCamera ? "Starting…" : "Ready to Pair"
            shortTitle = hasCamera ? "Starting" : "Not Paired"
            detail = hasCamera ? "Restoring your camera connection" : "Pair a camera to begin"
            tint = hasCamera ? .komaWaiting : Color(white: 0.55)
        }
    }
}
