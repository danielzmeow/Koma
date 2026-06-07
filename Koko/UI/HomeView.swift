//
//  HomeView.swift
//  Koko
//
//  The "Camera" tab: a big camera portrait, a monochrome status strip, and a
//  single grouped action block — modelled on minimal camera companion apps.
//

import CoreLocation
import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @Binding var selection: KokoTab

    @State private var showingPairing = false

    private var paired: PairedCamera? { model.camera.pairedCamera }
    private var isReady: Bool { model.camera.state == .ready }

    var body: some View {
        ZStack {
            KokoBackground()

            VStack(spacing: 0) {
                Spacer().frame(height: 44)
                header
                Spacer(minLength: 24)
                locationPanel
                Spacer(minLength: 24)
                pageControl
                Spacer().frame(height: 24)
                actionArea
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 28)
        }
        .sheet(isPresented: $showingPairing) { PairingView() }
    }

    // MARK: Header (title + subtitle + status strip)

    private var header: some View {
        VStack(spacing: 8) {
            Text(displayName)
                .font(.system(size: 28, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            statusStrip
                .padding(.top, 4)
        }
    }

    // MARK: Location panel

    /// Fills the central area with the live fix — detailed place, coordinates,
    /// and a freshness heartbeat — so it's obvious GPS keeps updating.
    @ViewBuilder
    private var locationPanel: some View {
        VStack(spacing: 16) {
            if let loc = model.location.location {
                placeHeadline
                coordinateRow(loc)
                freshnessLine(loc)
            } else {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text("Locating…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .background(Color.kokoSurface)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.kokoHairline, lineWidth: 1)
        )
    }

    private var placeHeadline: some View {
        VStack(spacing: 6) {
            Image(systemName: "mappin.and.ellipse")
                .font(.title3)
                .foregroundStyle(.white)
            Text(model.location.placeName ?? "Locating…")
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
        }
    }

    private func coordinateRow(_ loc: CLLocation) -> some View {
        HStack(spacing: 0) {
            coordCell("LATITUDE", Self.coordText(loc.coordinate.latitude, pos: "N", neg: "S"))
            Rectangle().fill(Color.kokoHairline).frame(width: 1, height: 36)
            coordCell("LONGITUDE", Self.coordText(loc.coordinate.longitude, pos: "E", neg: "W"))
        }
    }

    private func coordCell(_ label: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .tracking(1)
            Text(value)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity)
    }

    /// Re-renders every second so the "updated Ns ago" age and the blinking
    /// dot stay honest — a visible heartbeat that GPS is alive.
    private func freshnessLine(_ loc: CLLocation) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let age = max(0, ctx.date.timeIntervalSince(loc.timestamp))
            let fresh = age < 8
            let blink = Int(ctx.date.timeIntervalSince1970) % 2 == 0
            HStack(spacing: 6) {
                Circle()
                    .fill(fresh ? Color.green : Color.orange)
                    .frame(width: 6, height: 6)
                    .opacity(fresh && !blink ? 0.3 : 1)
                Text(Self.freshness(age: age, accuracy: loc.horizontalAccuracy))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Decimal-degrees coordinate with hemisphere suffix, e.g. "31.205830° N".
    private static func coordText(_ value: Double, pos: String, neg: String) -> String {
        String(format: "%.6f° %@", abs(value), value >= 0 ? pos : neg)
    }

    private static func freshness(age: TimeInterval, accuracy: CLLocationDistance) -> String {
        let ago: String
        if age < 2 { ago = "just now" }
        else if age < 60 { ago = "\(Int(age))s ago" }
        else if age < 3600 { ago = "\(Int(age / 60))m ago" }
        else { ago = "\(Int(age / 3600))h ago" }
        guard accuracy > 0 else { return "Updated \(ago)" }
        return "Updated \(ago) · ±\(Int(accuracy.rounded()))m"
    }

    /// Brand + model on one line, e.g. "FUJIFILM X-S20".
    private var displayName: String { paired?.displayName ?? "Koko" }

    private var subtitle: String {
        guard let paired else { return "No camera paired" }
        return paired.connectionDescription
    }

    private var statusStrip: some View {
        HStack(spacing: 22) {
            statusIcon(
                connected: ![.bluetoothOff, .noCamera, .paused].contains(model.camera.state),
                on: "antenna.radiowaves.left.and.right",
                off: "antenna.radiowaves.left.and.right.slash"
            )
            statusIcon(
                connected: model.camera.lastSentCoordinate != nil,
                on: "location.fill",
                off: "location.slash"
            )
            HStack(spacing: 5) {
                Image(systemName: "arrow.triangle.2.circlepath")
                Text("\(model.camera.syncCount)").monospacedDigit()
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(paired == nil ? Color.white.opacity(0.3) : .white)
        }
        .font(.footnote)
    }

    private func statusIcon(connected: Bool, on: String, off: String) -> some View {
        Image(systemName: connected ? on : off)
            .font(.footnote.weight(.medium))
            .foregroundStyle(connected ? .white : Color.white.opacity(0.3))
            .animation(.easeInOut, value: connected)
    }

    private var pageControl: some View {
        HStack(spacing: 18) {
            if paired != nil {
                Circle()
                    .fill(.white)
                    .frame(width: 8, height: 8)
            }
            Button {
                showingPairing = true
            } label: {
                Image(systemName: "plus")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(paired == nil ? .white : Color.white.opacity(0.5))
            }
        }
        .padding(.top, 16)
    }

    // MARK: Action area

    @ViewBuilder
    private var actionArea: some View {
        if paired == nil {
            Button { showingPairing = true } label: {
                Label("Pair a Camera", systemImage: "plus.circle.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
        } else {
            VStack(spacing: 16) {
                statusBadge
                quickActions
            }
        }
    }

    /// Compact pill standing in for the old status card — a coloured dot plus
    /// the short status text (e.g. "Looking for Camera", "Tagging Photos").
    private var statusBadge: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(status.tint)
                .frame(width: 7, height: 7)
            Text(status.title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color.kokoSurface))
        .overlay(Capsule().strokeBorder(Color.kokoHairline, lineWidth: 1))
        .animation(.easeInOut, value: status.title)
    }

    /// Three small icon tiles replacing the bulky Activity / GPS / Forget block.
    private var quickActions: some View {
        HStack(spacing: 12) {
            quickTile(icon: "dot.radiowaves.up.forward", label: "Activity") {
                selection = .activity
            }
            gpsTile
            quickTile(icon: "trash", label: "Forget",
                      tint: Color(red: 1, green: 0.42, blue: 0.42)) {
                model.forgetCamera()
            }
        }
    }

    private func quickTile(icon: String, label: String,
                           tint: Color = .white,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            tileBody(icon: icon, label: label, tint: tint)
        }
        .buttonStyle(.plain)
    }

    private var gpsTile: some View {
        let always = model.location.authorization == .authorizedAlways
        return Button(action: handleLocationTap) {
            tileBody(icon: always ? "location.fill" : "location.slash",
                     label: always ? "GPS On" : "GPS Fix",
                     tint: always ? .green : .orange)
        }
        .buttonStyle(.plain)
        .disabled(always)
    }

    private func tileBody(icon: String, label: String, tint: Color) -> some View {
        VStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
            Text(label)
                .font(.caption2)
        }
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Color.kokoSurface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.kokoHairline, lineWidth: 1)
        )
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
        StatusPresentation(model.camera.state, hasCamera: paired != nil,
                           lastSync: model.camera.lastSyncDate)
    }
}

private struct StatusPresentation {
    let title: String
    let detail: String
    let icon: String
    let tint: Color

    init(_ state: CameraConnectionState, hasCamera: Bool, lastSync: Date?) {
        switch state {
        case .ready:
            title = "Tagging Photos"
            detail = lastSync.map { "Last sync \($0.formatted(.relative(presentation: .numeric)))" }
                ?? "Writing GPS into every shot"
            icon = "checkmark.seal.fill"
            tint = .green
        case .searching, .connecting:
            title = "Looking for Camera"
            detail = "Turn the camera on and keep it nearby"
            icon = "dot.radiowaves.left.and.right"
            tint = .orange
        case .handshaking:
            title = "Connecting"
            detail = "Negotiating with the camera…"
            icon = "arrow.triangle.2.circlepath"
            tint = .orange
        case .disconnected:
            title = "Camera Away"
            detail = "Will reconnect automatically when in range"
            icon = "wifi.slash"
            tint = Color(white: 0.55)
        case .paused:
            title = "Paused"
            detail = "Koko is off. Turn it back on in Settings."
            icon = "pause.circle.fill"
            tint = Color(white: 0.55)
        case .bluetoothOff:
            title = "Bluetooth Off"
            detail = "Enable Bluetooth to connect"
            icon = "antenna.radiowaves.left.and.right.slash"
            tint = Color(red: 1, green: 0.42, blue: 0.42)
        case .unauthorized:
            title = "Bluetooth Blocked"
            detail = "Allow Bluetooth for Koko in Settings"
            icon = "exclamationmark.triangle.fill"
            tint = Color(red: 1, green: 0.42, blue: 0.42)
        case .noCamera:
            title = hasCamera ? "Starting…" : "Welcome to Koko"
            detail = hasCamera ? "Restoring your camera connection" : "Pair a camera to begin"
            icon = "camera.aperture"
            tint = hasCamera ? .orange : Color(white: 0.55)
        }
    }
}
