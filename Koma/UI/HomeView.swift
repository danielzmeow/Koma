//
//  HomeView.swift
//  Koma
//
//  The "Camera" tab: Fujifilm camera showcase stage, live BLE status pill,
//  and bottom-anchored 1:1 Square Hero Map Card.
//

import CoreLocation
import MapKit
import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.komaIsInSplitView) private var isInSplitView
    @Binding var selection: KomaTab

    @State private var showingPairing = false
    @State private var showingMapDetail = false
    @State private var showingShutter = false

    private var paired: PairedCamera? { model.camera.pairedCamera }
    private var state: CameraConnectionState { model.camera.state }
    private var canOpenShutter: Bool {
        state == .ready && (model.camera.shutterAvailable || model.isDemoMode)
    }
    private var isGPSUnavailable: Bool { state == .ready && !model.camera.geotagAvailable && !model.isDemoMode }
    private var effectiveStatusTint: Color {
        isGPSUnavailable ? .komaWaiting : status.tint
    }

    var body: some View {
        Group {
            if isInSplitView {
                homeContent
            } else {
                NavigationStack {
                    homeContent
                }
            }
        }
        .sheet(isPresented: $showingPairing) { PairingView() }
        .sheet(isPresented: $showingMapDetail) {
            if let loc = model.location.location {
                GeoMapDetailView(
                    location: loc,
                    placeName: model.location.placeName,
                    cameraName: paired?.displayName,
                    sent: model.camera.lastSentCoordinate,
                    isLive: state == .ready
                )
            }
        }
        .sheet(isPresented: $showingShutter) {
            BluetoothShutterSheet(shutter: model.shutter)
                .presentationDetents([.height(500)])
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled(
                    model.shutter.isBulbLocked || model.shutter.isHoldingShutter || model.shutter.isFocusing
                )
        }
    }

    private var homeContent: some View {
        ZStack {
            KomaBackground()

            if horizontalSizeClass == .regular {
                regularCockpitLayout
            } else {
                VStack(spacing: 10) {
                    Spacer(minLength: 4)

                    CameraModelStageView(
                        pairedCamera: paired,
                        state: state,
                        accentTint: effectiveStatusTint
                    )

                    Spacer(minLength: 6)

                    if let banner = permissionBanner {
                        banner
                    }

                    if let banner = liveActivityRestoreBanner {
                        banner
                    }

                    heroGeoArea
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
        }
        .komaNavTitle {
            if let paired {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    BrandWordmarkView(size: 14.5)
                        .alignmentGuide(.firstTextBaseline) { d in d[.bottom] }
                        .fixedSize()
                    Text(CameraAssetCatalog.modelTitle(for: paired))
                        .font(.system(size: 21, weight: .bold))
                        .tracking(-0.3)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            } else {
                Text("Koma")
                    .font(.system(size: 24, weight: .bold))
                    .tracking(-0.4)
                    .foregroundStyle(.primary)
            }
        }
        .toolbar {
            if #unavailable(iOS 26.0) {
                ToolbarItem(placement: .topBarTrailing) {
                    statusAndLinkPill
                }
            }
            if paired != nil {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    shutterToolbarButton
                    homeResumeControl
                }
            }
        }
    }

    // MARK: - iPad Regular-Width 2-Column Cockpit

    private var regularCockpitLayout: some View {
        GeometryReader { geo in
            let isSideBySide = geo.size.width >= 820
            ScrollView(showsIndicators: false) {
                if isSideBySide {
                    HStack(alignment: .top, spacing: 20) {
                        cockpitLeftColumn
                            .frame(minWidth: 320, maxWidth: 400)

                        cockpitRightMapPane(minHeight: max(500, geo.size.height - 48))
                            .frame(maxWidth: .infinity)
                    }
                    .padding(24)
                    .padding(.bottom, isInSplitView ? 0 : 96)
                } else {
                    VStack(spacing: 18) {
                        cockpitLeftColumn
                        cockpitRightMapPane(minHeight: 380)
                    }
                    .padding(20)
                    .padding(.bottom, isInSplitView ? 0 : 96)
                }
            }
        }
    }

    private var cockpitLeftColumn: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 12) {
                CameraModelStageView(
                    pairedCamera: paired,
                    state: state,
                    accentTint: effectiveStatusTint
                )
                .frame(maxWidth: .infinity)

                HStack(spacing: 8) {
                    statusDot
                    Text(isGPSUnavailable ? String(localized: "No GPS") : status.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    if let paired {
                        Text(paired.connectionDescription)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 4)
            }
            .komaCard(cornerRadius: 22, padding: 18)

            if let banner = permissionBanner {
                banner
            }

            if let banner = liveActivityRestoreBanner {
                banner
            }

            if model.camera.requiresManualRetry, let message = model.camera.connectionError {
                connectionErrorCard(message)
            } else if isGPSUnavailable {
                gpsUnavailableCard
            } else {
                cockpitTelemetryCard
            }

            cockpitQuickActions
        }
    }

    @ViewBuilder
    private var cockpitTelemetryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let loc = model.location.location {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: state == .ready ? "mappin.and.ellipse" : "mappin.slash")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(state == .ready ? Color.komaActive : Color.komaWaiting)
                    Text(model.location.placeName ?? Self.compactCoord(loc.coordinate))
                        .font(.headline)
                        .lineLimit(2)
                    Spacer(minLength: 6)
                    compactFreshness(loc, isOffline: state != .ready)
                }

                telemetryGrid(loc, dimmed: state != .ready)

                if let sent = model.camera.lastSentCoordinate {
                    LabeledContent("Last sent") {
                        Text(String(format: "%.5f°, %.5f°", sent.latitude, sent.longitude))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: state == .ready ? "location.circle" : "camera.aperture")
                        .font(.title3)
                        .foregroundStyle(status.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(paired == nil ? String(localized: "Ready to Pair") : status.title)
                            .font(.subheadline.weight(.semibold))
                        Text(paired == nil ? String(localized: "Pair a Fujifilm body to start automatic geotagging and BLE Wi-Fi wake.") : status.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .komaCard(cornerRadius: 22, padding: 16)
    }

    private var cockpitQuickActions: some View {
        VStack(spacing: 10) {
            if paired == nil {
                Button { showingPairing = true } label: {
                    Label("Pair a Fujifilm Camera", systemImage: "plus.circle.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
                .hoverEffect(.highlight)
            } else {
                HStack(spacing: 10) {
                    Button {
                        model.toggleBackgroundActive()
                    } label: {
                        Label(backgroundActiveLabel, systemImage: backgroundActiveIcon)
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(Color.komaPrimaryButtonFg)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)

                    Button {
                        selection = .transfer
                    } label: {
                        Label("Transfer", systemImage: "square.and.arrow.down.on.square")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(Color.komaSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.komaHairline, lineWidth: 1)
                            )
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                }

                Button {
                    showingShutter = true
                } label: {
                    HStack(spacing: 8) {
                        ShutterToolbarIcon(isEnabled: canOpenShutter, size: 17)
                        Text("Remote Shutter")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color.komaSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.komaHairline, lineWidth: 1)
                    )
                    .foregroundStyle(canOpenShutter ? .primary : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(!canOpenShutter)
                .opacity(canOpenShutter ? 1 : 0.5)
                .hoverEffect(.highlight)

                if state == .unauthorized {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    } label: {
                        Text("Open Settings")
                    }
                    .buttonStyle(GlassButtonStyle(prominent: false))
                    .hoverEffect(.highlight)
                }
            }
        }
    }

    @ViewBuilder
    private func cockpitRightMapPane(minHeight: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        if isGPSUnavailable {
            VStack(spacing: 14) {
                Image(systemName: "location.slash")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(Color.komaWaiting)
                    .frame(width: 64, height: 64)
                    .background(Color.komaWaiting.opacity(0.14), in: Circle())

                Text("GPS Sync Unavailable")
                    .font(.headline)
                    .foregroundStyle(.primary)

                Text("Connected to camera. Turn on Location Data Sync in your camera's Bluetooth settings if supported.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background(Color.komaSurface, in: shape)
            .overlay(shape.strokeBorder(Color.komaHairline, lineWidth: 1))
        } else if let loc = model.location.location {
            GeoMapCanvasView(
                location: loc,
                placeName: model.location.placeName,
                cameraName: paired?.displayName,
                sent: model.camera.lastSentCoordinate,
                isLive: state == .ready,
                showsOverlayControls: true
            )
            .frame(minHeight: minHeight)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.komaHairline, lineWidth: 1))
            .shadow(color: Color.black.opacity(0.06), radius: 14, y: 4)
        } else {
            VStack(spacing: 14) {
                Image(systemName: paired == nil ? "map" : "location.magnifyingglass")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 64, height: 64)
                    .background(Color.komaSubtleFill, in: Circle())

                Text(paired == nil ? String(localized: "Live Geotag Map") : String(localized: "Waiting for GPS Fix"))
                    .font(.headline)
                    .foregroundStyle(.primary)

                Text(
                    paired == nil
                        ? String(localized: "Once paired, your live coordinates, accuracy ring, and last geotagged position appear here.")
                        : String(localized: "Connect your camera over Bluetooth to begin streaming location updates.")
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            }
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background(Color.komaSurface, in: shape)
            .overlay(shape.strokeBorder(Color.komaHairline, lineWidth: 1))
        }
    }

    // MARK: Toolbar Status Pill & Resume Control

    private var backgroundActiveLabel: String {
        model.isBackgroundActive ? String(localized: "Pause") : String(localized: "Resume")
    }

    private var backgroundActiveIcon: String {
        model.isBackgroundActive ? "pause.fill" : "play.fill"
    }

    private var shutterToolbarButton: some View {
        Button {
            showingShutter = true
        } label: {
            ShutterToolbarIcon(isEnabled: canOpenShutter)
        }
        .disabled(!canOpenShutter)
        .accessibilityLabel(String(localized: "Remote Shutter"))
    }

    private var homeResumeControl: some View {
        Button {
            model.toggleBackgroundActive()
        } label: {
            Label(backgroundActiveLabel, systemImage: backgroundActiveIcon)
        }
    }

    @ViewBuilder
    private var statusAndLinkPill: some View {
        HStack(spacing: 6) {
            statusDot
            TimelineView(.periodic(from: .now, by: 5)) { context in
                Text(
                    state == .ready
                        ? (isGPSUnavailable ? String(localized: "No GPS") : model.gpsQuality(at: context.date).label)
                        : status.shortTitle
                )
            }
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)

            if let paired {
                if bluetoothActive {
                    BluetoothGlyph(size: 11.5)
                        .foregroundStyle(Color.primary.opacity(0.75))
                        .accessibilityLabel(String(localized: "Bluetooth active"))
                } else {
                    Image(systemName: "antenna.radiowaves.left.and.right.slash")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(state == .disconnected ? Color.komaWaiting : Color.secondary)
                        .accessibilityLabel(String(localized: "Bluetooth disconnected"))
                }

                if paired.fujifilmVariant != .basic {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(state == .ready ? Color.komaActive : Color.secondary.opacity(0.6))
                        .accessibilityLabel(String(localized: "Secure BLE link"))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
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
                    .fill(effectiveStatusTint)
                    .frame(width: 8, height: 8)
                    .opacity(dim ? 0.4 : 1)
                    .animation(.easeInOut(duration: 0.55), value: dim)
            }
        } else {
            Circle()
                .fill(effectiveStatusTint)
                .frame(width: 8, height: 8)
        }
    }

    // MARK: On-demand GPS permission banner

    private var permissionBanner: AnyView? {
        guard paired != nil,
              state == .ready,
              model.camera.geotagAvailable, !model.isDemoMode,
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
                        Text(isDenied ? String(localized: "Location Access Needed") : String(localized: "Enable Always Location"))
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
                .komaGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous), tint: Color.komaWaiting, interactive: true)
            }
            .buttonStyle(.plain)
        )
    }

    private var liveActivityRestoreBanner: AnyView? {
        guard model.shouldShowLiveActivityRestoreBanner else { return nil }
        let enabled = model.areLiveActivitiesEnabled

        return AnyView(
            Button {
                if enabled {
                    _ = model.restoreLiveActivity()
                } else if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "rectangle.badge.plus")
                        .font(.subheadline)
                        .foregroundStyle(Color.komaActive)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(enabled ? String(localized: "Live Activity Dismissed") : String(localized: "Live Activities Disabled"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(enabled
                             ? String(localized: "Tap to restore Lock Screen & Dynamic Island")
                             : String(localized: "Enable Live Activities in iOS Settings"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(enabled ? String(localized: "Show") : String(localized: "Settings"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.komaPrimaryButtonFg)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.komaPrimaryButtonBg, in: Capsule())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .komaGlassSurface(in: RoundedRectangle(cornerRadius: 16, style: .continuous), tint: Color.komaActive, interactive: true)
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
                if model.camera.geotagAvailable || model.isDemoMode {
                    liveHeroSquareMapCard
                } else {
                    gpsUnavailableCard
                }
            case .disconnected:
                if let message = model.camera.connectionError {
                    connectionErrorCard(message)
                } else {
                    standbySquareCard
                }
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

    private var gpsUnavailableCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "location.slash")
                .font(.title3)
                .foregroundStyle(Color.komaWaiting)
            VStack(alignment: .leading, spacing: 3) {
                Text("GPS Sync Unavailable")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("Connected to camera. Turn on Location Data Sync in your camera's Bluetooth settings if supported.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .komaCard(cornerRadius: 20, padding: 16)
    }

    @ViewBuilder
    private func connectionErrorCard(_ message: String) -> some View {
        if model.camera.isConnectionErrorDismissed {
            HStack(spacing: 12) {
                Button {
                    model.camera.showConnectionErrorDetails()
                } label: {
                    Label("Connection Interrupted", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.komaAlert)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Show connection details")
                Button("Retry") { model.retryCameraConnection() }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(Color.komaPrimaryButtonBg)
                    .foregroundStyle(Color.komaPrimaryButtonFg)
                    .frame(minHeight: 44)
            }
            .komaCard(cornerRadius: 20, padding: 16)
        } else {
            expandedConnectionErrorCard(message)
        }
    }

    private func expandedConnectionErrorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(Color.komaAlert)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Connection Interrupted")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
            }

            HStack(spacing: 10) {
                Button {
                    model.retryCameraConnection()
                } label: {
                    Text("Retry")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.komaPrimaryButtonFg)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.komaPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    model.camera.dismissConnectionError()
                } label: {
                    Text("Dismiss")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.komaHairline, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }

            Button {
                showingPairing = true
            } label: {
                Text("Pair Another")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .komaCard(cornerRadius: 20, padding: 16)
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
                            Text(model.location.placeName ?? String(localized: "Acquiring place…"))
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
                    offlineBannerText: String(localized: "Camera Away · Last Location")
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
                Button {
                    model.toggleBackgroundActive()
                } label: {
                    Label(backgroundActiveLabel, systemImage: backgroundActiveIcon)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.komaPrimaryButtonFg)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(Color.komaPrimaryButtonBg, in: Capsule())
                }
                .buttonStyle(.plain)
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
            Text(state == .handshaking ? String(localized: "Connecting…") : String(localized: "Looking for Camera…"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
        }
        .komaCard(cornerRadius: 20, padding: 16)
    }

    private var pausedCard: some View {
        Button {
            model.toggleBackgroundActive()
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
        label: LocalizedStringKey,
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
            let quality = model.gpsQuality(at: ctx.date)
            let fresh = !isOffline && quality == .tagging
            let sentAge = model.camera.lastSyncDate.map { max(0, ctx.date.timeIntervalSince($0)) }
            let blink = Int(ctx.date.timeIntervalSince1970) % 2 == 0
            HStack(spacing: 5) {
                if !isOffline && quality == .stationary {
                    Image(systemName: "leaf.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Circle()
                        .fill(fresh ? Color.komaActive : Color.komaWaiting)
                        .frame(width: 7, height: 7)
                        .opacity(fresh && !blink ? 0.35 : 1)
                }
                Text(isOffline ? Self.shortAge(age) : fresh ? "↑ " + Self.shortAge(sentAge ?? 0) : quality.label)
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
        if age < 2 { return String(localized: "Live") }
        if age < 60 { return String(localized: "\(Int(age))s ago") }
        if age < 3600 { return String(localized: "\(Int(age / 60))m ago") }
        return String(localized: "\(Int(age / 3600))h ago")
    }

    private func handleLocationTap() {
        switch model.location.authorization {
        case .denied, .restricted:
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        case .authorizedWhenInUse:
            if PairedCameraStore.hasAskedAlways {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } else {
                PairedCameraStore.hasAskedAlways = true
                model.requestLocationPermission()
            }
        default:
            model.requestLocationPermission()
        }
    }

    private var status: StatusPresentation {
        StatusPresentation(state, hasCamera: paired != nil, needsRetry: model.camera.requiresManualRetry)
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
                            .komaGlassCircle(interactive: true)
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
            .komaGlassCapsule(interactive: false)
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

    init(_ state: CameraConnectionState, hasCamera: Bool, needsRetry: Bool) {
        switch state {
        case .ready:
            title = String(localized: "Tagging Photos")
            shortTitle = String(localized: "Tagging")
            detail = String(localized: "Sending coordinates to camera")
            tint = .komaActive
        case .searching, .connecting:
            title = String(localized: "Looking for Camera")
            shortTitle = String(localized: "Searching")
            detail = String(localized: "Turn the camera on and keep it nearby")
            tint = .komaWaiting
        case .handshaking:
            title = String(localized: "Connecting")
            shortTitle = String(localized: "Connecting")
            detail = String(localized: "Negotiating with the camera…")
            tint = .komaWaiting
        case .disconnected:
            title = needsRetry ? String(localized: "Connection Interrupted") : String(localized: "Camera Away")
            shortTitle = needsRetry ? String(localized: "Disconnected") : String(localized: "Away")
            detail = needsRetry ? String(localized: "Tap Retry to reconnect") : String(localized: "Will reconnect automatically when in range")
            tint = needsRetry ? .komaAlert : .komaWaiting
        case .paused:
            title = String(localized: "Paused")
            shortTitle = String(localized: "Paused")
            detail = String(localized: "Koma is off")
            tint = Color(white: 0.50)
        case .bluetoothOff:
            title = String(localized: "Bluetooth Off")
            shortTitle = String(localized: "BT Off")
            detail = String(localized: "Turn on Bluetooth in Control Center to connect")
            tint = .komaAlert
        case .unauthorized:
            title = String(localized: "Bluetooth Blocked")
            shortTitle = String(localized: "Blocked")
            detail = String(localized: "Allow Bluetooth access for Koma in Settings")
            tint = .komaAlert
        case .noCamera:
            title = hasCamera ? String(localized: "Starting…") : String(localized: "Ready to Pair")
            shortTitle = hasCamera ? String(localized: "Starting") : String(localized: "Not Paired")
            detail = hasCamera ? String(localized: "Restoring your camera connection") : String(localized: "Pair a camera to begin")
            tint = hasCamera ? .komaWaiting : Color(white: 0.55)
        }
    }
}
