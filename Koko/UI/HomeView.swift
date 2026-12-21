//
//  HomeView.swift
//  Koko
//
//  The "Camera" tab: a HIG-aligned composition pairing a compact upper 3D
//  camera showcase stage with a bottom-anchored 1:1 Square Hero Map Card
//  (tappable to expand into full-screen interactive GeoMapDetailView).
//

import CoreLocation
import MapKit
import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @Binding var selection: KokoTab

    @State private var showingPairing = false
    @State private var showingMapDetail = false

    private var paired: PairedCamera? { model.camera.pairedCamera }
    private var state: CameraConnectionState { model.camera.state }

    var body: some View {
        ZStack {
            KokoBackground()

            VStack(spacing: 12) {
                header
                    .padding(.top, 10)

                Spacer(minLength: 4)

                CameraModelStageView(
                    pairedCamera: paired,
                    state: state,
                    accentTint: status.tint
                )

                Spacer(minLength: 8)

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

    // MARK: HIG Top Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if let paired {
                    Text(paired.brand.namePrefix)
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.6)
                        .foregroundStyle(.secondary)

                    Text(CameraAssetCatalog.modelTitle(for: paired))
                        .font(.system(size: 28, weight: .bold))
                        .tracking(-0.4)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                } else {
                    Text("Koko")
                        .font(.system(size: 30, weight: .bold))
                        .tracking(-0.5)
                        .foregroundStyle(.primary)
                }
            }

            Spacer(minLength: 8)

            statusAndLinkPill
        }
    }

    /// Compact HIG pill combining live connection state with icon-only link
    /// indicators (Bluetooth glyph + Secure shield) instead of verbose text.
    private var statusAndLinkPill: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                statusDot
                Text(status.shortTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
            }

            if let paired {
                Rectangle()
                    .fill(Color.kokoHairline)
                    .frame(width: 1, height: 12)

                HStack(spacing: 5) {
                    BluetoothGlyph(size: 11)
                        .foregroundStyle(bluetoothActive ? Color.primary.opacity(0.8) : Color.secondary.opacity(0.5))
                        .accessibilityLabel(bluetoothActive ? "Bluetooth connected" : "Bluetooth inactive")

                    if paired.brand == .fujifilm && paired.fujifilmVariant != .basic {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(state == .ready ? Color.kokoActive : Color.secondary)
                            .accessibilityLabel("Secure BLE link")
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(Color.kokoSurface, in: Capsule())
        .overlay(
            Capsule().strokeBorder(
                state == .ready ? status.tint.opacity(0.32) : Color.kokoHairline,
                lineWidth: 1
            )
        )
        .animation(.easeInOut(duration: 0.2), value: status.shortTitle)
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
                    .frame(width: 7, height: 7)
                    .opacity(dim ? 0.4 : 1)
                    .animation(.easeInOut(duration: 0.55), value: dim)
            }
        } else {
            Circle()
                .fill(status.tint)
                .frame(width: 7, height: 7)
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
                        .foregroundStyle(Color.kokoWaiting)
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
                .background(Color.kokoWaiting.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.kokoWaiting.opacity(0.28), lineWidth: 1)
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
            Label("Pair a Camera", systemImage: "plus.circle.fill")
        }
        .buttonStyle(PrimaryButtonStyle())
    }

    /// 1:1 Square Hero Map Card (live state) with floating frosted telemetry HUD.
    /// Tapping opens the full-screen interactive GeoMapDetailView.
    @ViewBuilder
    private var liveHeroSquareMapCard: some View {
        if let loc = model.location.location {
            Button {
                showingMapDetail = true
            } label: {
                SquareMapHeroShell(
                    coordinate: loc.coordinate,
                    accuracy: loc.horizontalAccuracy,
                    accentTint: Color.kokoActive,
                    isMuted: false
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .center, spacing: 8) {
                            Image(systemName: "mappin.and.ellipse")
                                .font(.subheadline)
                                .foregroundStyle(Color.kokoActive)
                            Text(model.location.placeName ?? "Acquiring place…")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            Spacer(minLength: 6)
                            compactFreshness(loc)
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
                VStack(alignment: .leading, spacing: 2) {
                    Text("Acquiring GPS fix…")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Waiting for satellite lock to feed the camera")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .kokoCard(cornerRadius: 22, padding: 16)
        }
    }

    /// 1:1 Square Map Card in Standby (Camera Away) when a last fix is known;
    /// still tappable to inspect the last tagged location in full-screen Maps.
    @ViewBuilder
    private var standbySquareCard: some View {
        if let loc = model.location.location {
            Button {
                showingMapDetail = true
            } label: {
                SquareMapHeroShell(
                    coordinate: loc.coordinate,
                    accuracy: loc.horizontalAccuracy,
                    accentTint: Color.secondary,
                    isMuted: true
                ) {
                        HStack(spacing: 8) {
                            Image(systemName: "moon.zzz.fill")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text(model.location.placeName ?? Self.compactCoord(loc.coordinate))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                            Text("Standby")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .buttonStyle(CardPressStyle())
            .accessibilityHint("Opens last tagged position on full-screen map")
        } else {
            HStack(spacing: 12) {
                Image(systemName: "moon.zzz.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text("Standby")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .kokoCard(cornerRadius: 22, padding: 16)
        }
    }

    private var connectingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(Color.kokoWaiting)
            Text(state == .handshaking ? "Connecting…" : "Looking for Camera…")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
        }
        .kokoCard(cornerRadius: 20, padding: 16)
    }

    private var pausedCard: some View {
        Button {
            model.setBackgroundActive(true)
        } label: {
            Text("Resume Koko")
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
                    .foregroundStyle(Color.kokoAlert)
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
        .kokoCard(cornerRadius: 20, padding: 16)
    }

    // MARK: Telemetry helpers

    private func telemetryGrid(_ loc: CLLocation, dimmed: Bool) -> some View {
        HStack(spacing: 0) {
            telemetryCell(
                label: "Lat",
                value: Self.coordText(loc.coordinate.latitude, pos: "N", neg: "S"),
                dimmed: dimmed
            )
            Rectangle().fill(Color.kokoHairline).frame(width: 1, height: 26)
            telemetryCell(
                label: "Lon",
                value: Self.coordText(loc.coordinate.longitude, pos: "E", neg: "W"),
                dimmed: dimmed
            )
            Rectangle().fill(Color.kokoHairline).frame(width: 1, height: 26)
            telemetryCell(
                label: "Alt",
                value: "\(Int(loc.altitude.rounded())) m",
                dimmed: dimmed,
                maxWidth: 66
            )
        }
        .padding(.vertical, 8)
        .background(Color.kokoSubtleFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func telemetryCell(
        label: String,
        value: String,
        dimmed: Bool,
        maxWidth: CGFloat? = .infinity
    ) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(dimmed ? Color.primary.opacity(0.5) : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: maxWidth)
        .padding(.horizontal, 6)
    }

    private func compactFreshness(_ loc: CLLocation) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let age = max(0, ctx.date.timeIntervalSince(loc.timestamp))
            let fresh = age < 8
            let blink = Int(ctx.date.timeIntervalSince1970) % 2 == 0
            HStack(spacing: 5) {
                Circle()
                    .fill(fresh ? Color.kokoActive : Color.kokoWaiting)
                    .frame(width: 6, height: 6)
                    .opacity(fresh && !blink ? 0.35 : 1)
                Text(Self.shortAge(age))
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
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
    @ViewBuilder let hudContent: () -> HUDContent

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)

        ZStack {
            mapContent
                .saturation(isMuted ? 0.12 : 0.9)
                .allowsHitTesting(false)

            // Center location reticle (shifted slightly upward so it clears the bottom HUD cleanly)
            ZStack {
                Circle()
                    .fill(accentTint.opacity(isMuted ? 0.14 : 0.24))
                    .frame(width: 38, height: 38)
                Circle()
                    .fill(accentTint)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2.2))
                    .shadow(color: Color.black.opacity(0.28), radius: 5, y: 2)
            }
            .offset(y: -36)

            VStack {
                // Top frosted micro-badges + expand affordance
                HStack(spacing: 6) {
                    mapBadge("WGS-84")
                    if accuracy > 0 {
                        mapBadge("±\(Int(accuracy.rounded())) m")
                    }
                    Spacer()
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 28, height: 28)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().strokeBorder(Color.kokoHairline, lineWidth: 0.6))
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)

                Spacer()

                // Floating frosted glass telemetry HUD inside the 1:1 square
                hudContent()
                    .padding(13)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.kokoHairline, lineWidth: 0.8)
                    )
                    .padding(10)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.kokoHairline, lineWidth: 1))
        .shadow(color: Color.black.opacity(0.08), radius: 16, y: 6)
    }

    @ViewBuilder
    private var mapContent: some View {
        // Offset center slightly south so the visual reticle sits nicely in the upper open half of the 1:1 square
        let shiftedCenter = CLLocationCoordinate2D(
            latitude: coordinate.latitude - 0.00055,
            longitude: coordinate.longitude
        )
        let region = MKCoordinateRegion(
            center: shiftedCenter,
            span: MKCoordinateSpan(latitudeDelta: 0.0048, longitudeDelta: 0.0048)
        )
        if #available(iOS 17.0, *) {
            Map(initialPosition: .region(region), interactionModes: [])
                .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
                .id("\(Int((coordinate.latitude * 1000).rounded()))_\(Int((coordinate.longitude * 1000).rounded()))")
        } else {
            Map(coordinateRegion: .constant(region), interactionModes: [])
        }
    }

    private func mapBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.kokoHairline, lineWidth: 0.6))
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
            tint = .kokoActive
        case .searching, .connecting:
            title = "Looking for Camera"
            shortTitle = "Searching"
            detail = "Turn the camera on and keep it nearby"
            tint = .kokoWaiting
        case .handshaking:
            title = "Connecting"
            shortTitle = "Connecting"
            detail = "Negotiating with the camera…"
            tint = .kokoWaiting
        case .disconnected:
            title = "Camera Away"
            shortTitle = "Away"
            detail = "Will reconnect automatically when in range"
            tint = Color(white: 0.55)
        case .paused:
            title = "Paused"
            shortTitle = "Paused"
            detail = "Koko is off"
            tint = Color(white: 0.50)
        case .bluetoothOff:
            title = "Bluetooth Off"
            shortTitle = "BT Off"
            detail = "Turn on Bluetooth in Control Center to connect"
            tint = .kokoAlert
        case .unauthorized:
            title = "Bluetooth Blocked"
            shortTitle = "Blocked"
            detail = "Allow Bluetooth access for Koko in Settings"
            tint = .kokoAlert
        case .noCamera:
            title = hasCamera ? "Starting…" : "Ready to Pair"
            shortTitle = hasCamera ? "Starting" : "Not Paired"
            detail = hasCamera ? "Restoring your camera connection" : "Pair a camera to begin"
            tint = hasCamera ? .kokoWaiting : Color(white: 0.55)
        }
    }
}
