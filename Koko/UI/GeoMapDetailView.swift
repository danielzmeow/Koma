//
//  GeoMapDetailView.swift
//  Koko
//
//  Full-screen interactive map sheet opened by tapping the 1:1 Hero Map on
//  the Home screen. Uses native NavigationStack toolbar chrome, segmented
//  Picker, MapCameraPosition recentering, and safeAreaInset bottom telemetry.
//

import CoreLocation
import MapKit
import SwiftUI
import UIKit

struct GeoMapDetailView: View {
    let location: CLLocation
    let placeName: String?
    let cameraName: String?
    let isLive: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var styleMode: MapStyleMode = .standard
    @State private var copied = false
    @State private var recenterTrigger = 0

    enum MapStyleMode: String, CaseIterable, Identifiable {
        case standard = "Map"
        case hybrid = "Hybrid"
        case imagery = "Satellite"

        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            interactiveMap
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
                                Text(mode.rawValue).tag(mode)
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
        }
    }

    // MARK: Interactive Map

    @ViewBuilder
    private var interactiveMap: some View {
        if #available(iOS 17.0, *) {
            InteractiveMapView17(
                location: location,
                cameraName: cameraName,
                isLive: isLive,
                styleMode: styleMode,
                recenterTrigger: recenterTrigger
            )
        } else {
            let region = MKCoordinateRegion(
                center: location.coordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
            )
            Map(coordinateRegion: .constant(region))
        }
    }

    // MARK: Bottom Frosted Telemetry Sheet

    private var bottomTelemetrySheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(isLive ? Color.kokoActive : Color.secondary)
                            .frame(width: 7, height: 7)
                        Text(isLive ? "Live EXIF Coordinate" : "Last Tagged Position")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    Text(placeName ?? "WGS-84 Fix")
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
                    .background(Color.kokoSubtleFill, in: Capsule())
            }

            HStack(spacing: 0) {
                detailStat("Latitude", Self.coordText(location.coordinate.latitude, pos: "N", neg: "S"))
                Rectangle().fill(Color.kokoHairline).frame(width: 1, height: 28)
                detailStat("Longitude", Self.coordText(location.coordinate.longitude, pos: "E", neg: "W"))
                Rectangle().fill(Color.kokoHairline).frame(width: 1, height: 28)
                detailStat("Altitude", "\(Int(location.altitude.rounded())) m", maxWidth: 74)
            }
            .padding(.vertical, 10)
            .background(Color.kokoSubtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 10) {
                Button {
                    copyCoordinates()
                } label: {
                    Label(copied ? "Copied" : "Copy Coords", systemImage: copied ? "checkmark" : "doc.on.doc")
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
                .tint(Color.kokoPrimaryButtonBg)
                .foregroundStyle(Color.kokoPrimaryButtonFg)
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.kokoHairline, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 20, y: 8)
    }

    private func detailStat(_ label: String, _ value: String, maxWidth: CGFloat? = .infinity) -> some View {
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
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            withAnimation(.easeInOut(duration: 0.2)) { copied = false }
        }
    }

    private func openInAppleMaps() {
        let placemark = MKPlacemark(coordinate: location.coordinate)
        let item = MKMapItem(placemark: placemark)
        item.name = placeName ?? cameraName ?? "Koko Geotag"
        item.openInMaps(launchOptions: [
            MKLaunchOptionsMapCenterKey: NSValue(mkCoordinate: location.coordinate),
        ])
    }

    private static func coordText(_ value: Double, pos: String, neg: String) -> String {
        String(format: "%.6f°%@", abs(value), value >= 0 ? pos : neg)
    }
}

// MARK: - iOS 17+ Interactive Map with Smooth Camera Position

@available(iOS 17.0, *)
private struct InteractiveMapView17: View {
    let location: CLLocation
    let cameraName: String?
    let isLive: Bool
    let styleMode: GeoMapDetailView.MapStyleMode
    let recenterTrigger: Int

    @State private var cameraPosition: MapCameraPosition

    init(
        location: CLLocation,
        cameraName: String?,
        isLive: Bool,
        styleMode: GeoMapDetailView.MapStyleMode,
        recenterTrigger: Int
    ) {
        self.location = location
        self.cameraName = cameraName
        self.isLive = isLive
        self.styleMode = styleMode
        self.recenterTrigger = recenterTrigger
        let region = MKCoordinateRegion(
            center: location.coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
        )
        _cameraPosition = State(initialValue: .region(region))
    }

    var body: some View {
        Map(position: $cameraPosition) {
            if location.horizontalAccuracy > 0 {
                MapCircle(center: location.coordinate, radius: location.horizontalAccuracy)
                    .foregroundStyle((isLive ? Color.kokoActive : Color.secondary).opacity(0.14))
                    .stroke((isLive ? Color.kokoActive : Color.secondary).opacity(0.45), lineWidth: 1)
            }

            Annotation(cameraName ?? "Koko", coordinate: location.coordinate) {
                ZStack {
                    Circle()
                        .fill((isLive ? Color.kokoActive : Color.secondary).opacity(0.24))
                        .frame(width: 38, height: 38)
                    Circle()
                        .fill(isLive ? Color.kokoActive : Color.secondary)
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
        .onChange(of: recenterTrigger) { _ in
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
        switch styleMode {
        case .standard:
            return .standard(elevation: .realistic)
        case .hybrid:
            return .hybrid(elevation: .realistic)
        case .imagery:
            return .imagery(elevation: .realistic)
        }
    }
}

#if DEBUG
@available(iOS 17.0, *)
#Preview("GeoMapDetail · Live") {
    GeoMapDetailView(
        location: CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 31.20583, longitude: 121.44612),
            altitude: 14.2,
            horizontalAccuracy: 12.0,
            verticalAccuracy: 4.0,
            timestamp: Date()
        ),
        placeName: "Hengshan Rd 880, Xuhui",
        cameraName: "FUJIFILM X-E5",
        isLive: true
    )
}
#endif
