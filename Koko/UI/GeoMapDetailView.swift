//
//  GeoMapDetailView.swift
//  Koko
//
//  Full-screen interactive map sheet opened by tapping the 1:1 Hero Map on
//  the Home screen. Supports pan/zoom, map style switching, accuracy overlay,
//  copying exact WGS-84 coordinates, and hand-off to Apple Maps.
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
    @State private var recenterToken = UUID()

    private enum MapStyleMode: String, CaseIterable, Identifiable {
        case standard = "Map"
        case hybrid = "Hybrid"
        case imagery = "Satellite"

        var id: String { rawValue }
    }

    var body: some View {
        ZStack {
            interactiveMap
                .ignoresSafeArea()

            VStack {
                topControls
                Spacer()
                bottomTelemetrySheet
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 16)
        }
    }

    // MARK: Interactive Map

    @ViewBuilder
    private var interactiveMap: some View {
        let region = MKCoordinateRegion(
            center: location.coordinate,
            span: MKCoordinateSpan(latitudeDelta: 0.005, longitudeDelta: 0.005)
        )
        if #available(iOS 17.0, *) {
            Map(initialPosition: .region(region)) {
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
            .id(recenterToken)
        } else {
            Map(coordinateRegion: .constant(region))
        }
    }

    @available(iOS 17.0, *)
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

    // MARK: Floating Top Controls

    private var topControls: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.kokoHairline, lineWidth: 0.75))
            }

            Spacer()

            HStack(spacing: 2) {
                ForEach(MapStyleMode.allCases) { mode in
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            styleMode = mode
                        }
                    } label: {
                        Text(mode.rawValue)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(styleMode == mode ? Color.kokoPrimaryButtonFg : Color.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                styleMode == mode ? AnyShapeStyle(Color.kokoPrimaryButtonBg) : AnyShapeStyle(.clear),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.kokoHairline, lineWidth: 0.75))

            Button {
                recenterToken = UUID()
            } label: {
                Image(systemName: "location.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.kokoHairline, lineWidth: 0.75))
            }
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
                    UIPasteboard.general.string = String(
                        format: "%.6f, %.6f",
                        location.coordinate.latitude,
                        location.coordinate.longitude
                    )
                    withAnimation(.easeInOut(duration: 0.2)) { copied = true }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                        withAnimation(.easeInOut(duration: 0.2)) { copied = false }
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy Coords", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.kokoSubtleFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.kokoHairline, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)

                Button {
                    openInAppleMaps()
                } label: {
                    Label("Apple Maps", systemImage: "map.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.kokoPrimaryButtonFg)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.kokoPrimaryButtonBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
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
