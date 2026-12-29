//
//  GeoMapDetailView.swift
//  Koma
//
//  Full-screen interactive map sheet opened by tapping the 1:1 Hero Map.
//

import CoreLocation
import MapKit
import SwiftUI
import UIKit

struct GeoMapDetailView: View {
    let location: CLLocation
    let placeName: String?
    let cameraName: String?
    let sent: CLLocationCoordinate2D?
    let isLive: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var styleMode: MapStyleMode = .standard
    @State private var copied = false
    @State private var copiedResetTask: Task<Void, Never>?
    @State private var recenterTrigger = 0

    enum MapStyleMode: String, CaseIterable, Identifiable {
        case standard = "Map"
        case hybrid = "Hybrid"
        case imagery = "Satellite"

        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .standard: return "Map"
            case .hybrid: return "Hybrid"
            case .imagery: return "Satellite"
            }
        }
    }

    private var deviceLocationLabel: String {
        if UIDevice.current.userInterfaceIdiom == .pad {
            return isLive ? String(localized: "iPad location") : String(localized: "Last iPad location")
        }
        return isLive ? String(localized: "iPhone location") : String(localized: "Last iPhone location")
    }

    var body: some View {
        NavigationStack {
            GeoMapCanvasView(
                location: location,
                placeName: placeName,
                cameraName: cameraName,
                sent: sent,
                isLive: isLive,
                showsOverlayControls: false,
                externalStyleMode: $styleMode,
                externalRecenterTrigger: recenterTrigger
            )
            .ignoresSafeArea()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomTelemetrySheet
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if #available(iOS 26.0, *) {
                        Button(role: .close) {
                            dismiss()
                        }
                    } else {
                        Button {
                            dismiss()
                        } label: {
                            Label("Close", systemImage: "xmark")
                        }
                    }
                }

                ToolbarItem(placement: .principal) {
                    Picker("Map Style", selection: $styleMode.animation(.easeInOut(duration: 0.2))) {
                        ForEach(MapStyleMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        recenterTrigger += 1
                    } label: {
                        Label("Recenter", systemImage: "location.fill")
                    }
                }
            }
            .onDisappear {
                copiedResetTask?.cancel()
                copiedResetTask = nil
                copied = false
            }
        }
    }

    private var bottomTelemetrySheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isLive ? Color.komaActive : Color.secondary)
                            .frame(width: 7, height: 7)
                        Text(deviceLocationLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    Text(placeName ?? String(localized: "WGS-84 Fix"))
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                }

                Spacer()

                Text("WGS-84")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.komaSubtleFill, in: Capsule())
            }

            HStack(spacing: 0) {
                detailStat("Latitude", Self.coordText(location.coordinate.latitude, pos: "N", neg: "S"))
                Rectangle().fill(Color.komaHairline).frame(width: 1, height: 28)
                detailStat("Longitude", Self.coordText(location.coordinate.longitude, pos: "E", neg: "W"))
                Rectangle().fill(Color.komaHairline).frame(width: 1, height: 28)
                detailStat("Altitude", "\(Int(location.altitude.rounded())) m", maxWidth: 74)
            }
            .padding(.vertical, 10)
            .background(Color.komaSubtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if let sent {
                LabeledContent("Last sent", value: String(format: "%.5f°, %.5f°", sent.latitude, sent.longitude))
                    .font(.caption.monospacedDigit())
            }

            HStack(spacing: 10) {
                Button {
                    copyCoordinates()
                } label: {
                    Label(copied ? String(localized: "Copied") : String(localized: "Copy Coords"), systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.roundedRectangle(radius: 12))

                Button {
                    openInAppleMaps()
                } label: {
                    Label("Apple Maps", systemImage: "map.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .tint(Color.komaPrimaryButtonBg)
                .foregroundStyle(Color.komaPrimaryButtonFg)
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.komaHairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 20, y: 8)
    }

    private func detailStat(_ label: LocalizedStringKey, _ value: String, maxWidth: CGFloat? = .infinity) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: maxWidth)
        .padding(.horizontal, 6)
    }

    private func copyCoordinates() {
        UIPasteboard.general.string = String(
            format: "%.6f, %.6f",
            location.coordinate.latitude,
            location.coordinate.longitude
        )
        withAnimation(.easeInOut(duration: 0.2)) { copied = true }
        copiedResetTask?.cancel()
        copiedResetTask = Task { @MainActor in
            try? await Task.sleep(for: KomaTiming.copyFeedbackDuration)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) { copied = false }
        }
    }

    private func openInAppleMaps() {
        let placemark = MKPlacemark(coordinate: location.coordinate)
        let item = MKMapItem(placemark: placemark)
        item.name = placeName ?? cameraName ?? String(localized: "Koma Geotag")
        item.openInMaps(launchOptions: [
            MKLaunchOptionsMapCenterKey: NSValue(mkCoordinate: location.coordinate),
        ])
    }

    private static func coordText(_ value: Double, pos: String, neg: String) -> String {
        String(format: "%.6f°%@", abs(value), value >= 0 ? pos : neg)
    }
}

/// Reusable interactive MapKit canvas with live/last location pin, accuracy
/// halo, optional map style switcher, recenter control, and compact LAT/LON/ALT overlay.
struct GeoMapCanvasView: View {
    let location: CLLocation
    let placeName: String?
    let cameraName: String?
    let sent: CLLocationCoordinate2D?
    let isLive: Bool
    var showsOverlayControls: Bool = true
    var externalStyleMode: Binding<GeoMapDetailView.MapStyleMode>? = nil
    var externalRecenterTrigger: Int = 0

    @State private var localStyleMode: GeoMapDetailView.MapStyleMode = .standard
    @State private var localRecenterTrigger = 0
    @State private var cameraPosition: MapCameraPosition

    private var activeStyleMode: GeoMapDetailView.MapStyleMode {
        externalStyleMode?.wrappedValue ?? localStyleMode
    }

    private var styleBinding: Binding<GeoMapDetailView.MapStyleMode> {
        externalStyleMode ?? $localStyleMode
    }

    private var activeRecenterTrigger: Int {
        externalRecenterTrigger + localRecenterTrigger
    }

    private var deviceAnnotationTitle: String {
        UIDevice.current.userInterfaceIdiom == .pad
            ? String(localized: "iPad")
            : String(localized: "iPhone")
    }

    init(
        location: CLLocation,
        placeName: String? = nil,
        cameraName: String?,
        sent: CLLocationCoordinate2D?,
        isLive: Bool,
        showsOverlayControls: Bool = true,
        externalStyleMode: Binding<GeoMapDetailView.MapStyleMode>? = nil,
        externalRecenterTrigger: Int = 0
    ) {
        self.location = location
        self.placeName = placeName
        self.cameraName = cameraName
        self.sent = sent
        self.isLive = isLive
        self.showsOverlayControls = showsOverlayControls
        self.externalStyleMode = externalStyleMode
        self.externalRecenterTrigger = externalRecenterTrigger
        let region = MKCoordinateRegion(
            center: location.coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
        )
        _cameraPosition = State(initialValue: .region(region))
    }

    var body: some View {
        ZStack {
            Map(position: $cameraPosition) {
                if location.horizontalAccuracy > 0 {
                    MapCircle(center: location.coordinate, radius: location.horizontalAccuracy)
                        .foregroundStyle((isLive ? Color.komaActive : Color.secondary).opacity(0.14))
                        .stroke((isLive ? Color.komaActive : Color.secondary).opacity(0.45), lineWidth: 1)
                }

                if let sent {
                    Annotation("Last sent", coordinate: sent, anchor: .bottom) {
                        Image(systemName: "camera.fill")
                            .padding(6)
                            .background(.regularMaterial, in: Circle())
                            .padding(.bottom, 14)
                    }
                }

                Annotation(deviceAnnotationTitle, coordinate: location.coordinate, anchor: .center) {
                    ZStack {
                        Circle()
                            .fill((isLive ? Color.komaActive : Color.secondary).opacity(0.24))
                            .frame(width: 38, height: 38)
                        Circle()
                            .fill(isLive ? Color.komaActive : Color.secondary)
                            .frame(width: 14, height: 14)
                            .overlay(Circle().strokeBorder(.white, lineWidth: 2.5))
                            .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
                    }
                }
            }
            .mapStyle(resolvedMapStyle)
            .mapControls {
                MapCompass()
                MapScaleView()
            }

            if showsOverlayControls {
                VStack {
                    HStack(spacing: 10) {
                        Picker("Map Style", selection: styleBinding.animation(.easeInOut(duration: 0.2))) {
                            ForEach(GeoMapDetailView.MapStyleMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 240)
                        .padding(4)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                        Spacer()

                        Button {
                            localRecenterTrigger += 1
                        } label: {
                            Image(systemName: "location.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 44, height: 44)
                                .background(.regularMaterial, in: Circle())
                                .overlay(Circle().strokeBorder(Color.komaHairline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityLabel("Recenter")
                    }
                    .padding(14)

                    Spacer()

                    KomaTelemetryWell(cells: [
                        .init(label: "LAT", value: Self.compactCoord(location.coordinate.latitude, pos: "N", neg: "S")),
                        .init(label: "LON", value: Self.compactCoord(location.coordinate.longitude, pos: "E", neg: "W")),
                        .init(label: "ALT", value: "\(Int(location.altitude.rounded())) m"),
                    ])
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.komaHairline, lineWidth: 1)
                    )
                    .padding(14)
                }
            }
        }
        .onChange(of: activeRecenterTrigger) { _, _ in
            let region = MKCoordinateRegion(
                center: location.coordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
            )
            withAnimation(.easeInOut(duration: 0.35)) {
                cameraPosition = .region(region)
            }
        }
    }

    private var resolvedMapStyle: MapStyle {
        switch activeStyleMode {
        case .standard: return .standard(elevation: .realistic)
        case .hybrid: return .hybrid(elevation: .realistic)
        case .imagery: return .imagery(elevation: .realistic)
        }
    }

    private static func compactCoord(_ value: Double, pos: String, neg: String) -> String {
        String(format: "%.5f°%@", abs(value), value >= 0 ? pos : neg)
    }
}
