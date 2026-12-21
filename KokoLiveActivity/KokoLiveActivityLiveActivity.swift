//
//  KokoLiveActivityLiveActivity.swift
//  KokoLiveActivity
//
//  Lock Screen, Always-On Display, Smart Stack (.small), and Dynamic Island UI
//  for Koko's real-time camera EXIF geotagging Live Activity.
//

import ActivityKit
import AppIntents
import SwiftUI
import UIKit
import WidgetKit

struct GeotagLiveActivity: Widget {
    var body: some WidgetConfiguration {
        GeotagLiveActivityConfiguration.make()
    }
}

@available(iOS 18.0, *)
struct GeotagLiveActivityWithSmartStack: Widget {
    var body: some WidgetConfiguration {
        GeotagLiveActivityConfiguration.make()
            .supplementalActivityFamilies([.small])
    }
}

private enum GeotagLiveActivityConfiguration {
    static func make() -> some WidgetConfiguration {
        ActivityConfiguration(for: GeotagActivityAttributes.self) { context in
            Group {
                if #available(iOS 18.0, *) {
                    AdaptiveLockScreenBanner(state: context.state)
                } else {
                    LockScreenBannerView(state: context.state)
                }
            }
            .widgetURL(URL(string: "koko://camera"))
            .activityBackgroundTint(ActivityPalette.adaptiveBannerTint)
            .activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { context in
            let state = context.state
            let tint = ActivityPalette.tint(for: state.status)

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    CameraIdentityRow(
                        brand: state.brand,
                        modelTitle: state.modelTitle,
                        size: 14,
                        dimmed: false
                    )
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    StatusBadgeView(status: state.status, isAOD: false)
                        .padding(.trailing, 2)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Image(systemName: state.status.placeSymbolName)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(tint)
                                    .frame(width: 17)

                                Text(LocationFormatter.primaryLine(for: state))
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }

                            if let coords = LocationFormatter.compactCoordinateLine(for: state),
                               state.placeName?.isEmpty == false {
                                Text(coords)
                                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.82)
                                    .padding(.leading, 23)
                            }

                            FreshnessMetaView(state: state, isAOD: false)
                                .padding(.leading, 23)
                        }

                        Spacer(minLength: 4)

                        ToggleActionButton(status: state.status, size: 40, onDarkSurface: true)
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                }
            } compactLeading: {
                Image(systemName: state.status.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
            } compactTrailing: {
                if let badge = state.status.compactBadge {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(tint)
                        .lineLimit(1)
                } else {
                    Text(state.compactModelLabel)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            } minimal: {
                Image(systemName: state.status.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .widgetURL(URL(string: "koko://camera"))
            .keylineTint(tint)
        }
    }
}

// MARK: - Adaptive Container (iOS 18+ Smart Stack / Watch .small vs Lock Screen)

@available(iOS 18.0, *)
private struct AdaptiveLockScreenBanner: View {
    @Environment(\.activityFamily) private var family
    let state: GeotagActivityAttributes.ContentState

    var body: some View {
        switch family {
        case .small:
            SmallActivityBannerView(state: state)
        default:
            LockScreenBannerView(state: state)
        }
    }
}

// MARK: - Lock Screen Banner

private struct LockScreenBannerView: View {
    @Environment(\.isLuminanceReduced) private var isAOD
    @Environment(\.colorScheme) private var colorScheme
    let state: GeotagActivityAttributes.ContentState

    private var tint: Color {
        isAOD ? Color.primary.opacity(0.65) : ActivityPalette.tint(for: state.status)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Single-line Brand + Model (matched cap-height) | Status Pill + Pause/Resume Action
            HStack(alignment: .center, spacing: 8) {
                CameraIdentityRow(
                    brand: state.brand,
                    modelTitle: state.modelTitle,
                    size: 15,
                    dimmed: isAOD
                )

                Spacer(minLength: 6)

                HStack(spacing: 7) {
                    StatusBadgeView(status: state.status, isAOD: isAOD)
                    if !isAOD {
                        ToggleActionButton(
                            status: state.status,
                            size: 28,
                            onDarkSurface: colorScheme == .dark
                        )
                    }
                }
            }

            // Row 2: Place Name + Freshness + Readable Monospaced Coordinates underneath
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: state.status.placeSymbolName)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 17)

                    Text(LocationFormatter.primaryLine(for: state))
                        .font(.system(size: 16.5, weight: .semibold))
                        .foregroundStyle(isAOD ? .secondary : .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)

                    Spacer(minLength: 6)

                    FreshnessMetaView(state: state, isAOD: isAOD)
                }

                if let coords = LocationFormatter.compactCoordinateLine(for: state),
                   state.placeName?.isEmpty == false {
                    Text(coords)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(isAOD ? .tertiary : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .padding(.leading, 23)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }
}

// MARK: - Small Family (Apple Watch Smart Stack / Compact Surfaces)

private struct SmallActivityBannerView: View {
    let state: GeotagActivityAttributes.ContentState

    private var tint: Color { ActivityPalette.tint(for: state.status) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(state.modelTitle)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Circle()
                        .fill(tint)
                        .frame(width: 6, height: 6)
                    Text(state.status.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint)
                }
            }

            Text(LocationFormatter.primaryLine(for: state))
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if let coords = LocationFormatter.compactCoordinateLine(for: state, includeAltitude: false),
               state.placeName?.isEmpty == false {
                Text(coords)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

// MARK: - Reusable Subcomponents

/// Single-line brand wordmark asset paired beside the camera model with
/// exact baseline & cap-height matching so both scale in lockstep.
private struct CameraIdentityRow: View {
    let brand: GeotagActivityBrand
    let modelTitle: String
    let size: CGFloat
    let dimmed: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            lockup(at: size)
            lockup(at: size * 0.86)
            lockup(at: size * 0.74)
        }
    }

    private func lockup(at stepSize: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: stepSize * 0.45) {
            BrandLogoView(brand: brand, capHeight: stepSize * 0.72, dimmed: dimmed)
                .alignmentGuide(.firstTextBaseline) { d in d[.bottom] }
                .fixedSize()

            Text(modelTitle)
                .font(.system(size: stepSize, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(dimmed ? .secondary : .primary)
                .fixedSize(horizontal: true, vertical: false)
        }
        .lineLimit(1)
    }
}

/// Official cropped wordmark asset (FUJIFILM, SONY, Canon).
private struct BrandLogoView: View {
    let brand: GeotagActivityBrand
    let capHeight: CGFloat
    let dimmed: Bool

    var body: some View {
        if let assetName = brand.logoAssetName {
            Image(assetName)
                .renderingMode(brand == .canon && !dimmed ? .original : .template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(height: brand == .canon ? capHeight * 1.12 : capHeight)
                .foregroundStyle(dimmed ? .secondary : .primary)
        } else {
            Text("KOKO")
                .font(.system(size: capHeight / 0.72, weight: .heavy))
                .tracking(0.6)
                .foregroundStyle(.secondary)
        }
    }
}

private struct StatusBadgeView: View {
    let status: GeotagActivityStatus
    let isAOD: Bool

    private var tint: Color { ActivityPalette.tint(for: status) }

    var body: some View {
        HStack(spacing: 5) {
            if isAOD {
                Circle()
                    .strokeBorder(Color.primary.opacity(0.55), lineWidth: 1.2)
                    .frame(width: 6, height: 6)
            } else {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
            }

            Text(status.label)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(isAOD ? Color.primary.opacity(0.7) : tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            isAOD ? Color.clear : tint.opacity(0.15),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(
                isAOD ? Color.primary.opacity(0.22) : tint.opacity(0.32),
                lineWidth: 0.8
            )
        )
    }
}

private struct ToggleActionButton: View {
    let status: GeotagActivityStatus
    let size: CGFloat
    let onDarkSurface: Bool

    var body: some View {
        if #available(iOS 17.0, *), status.supportsToggleAction {
            let isPaused = status == .paused
            Button(intent: ToggleGeotagIntent()) {
                Image(systemName: isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: size, height: size)
                    .background(
                        (onDarkSurface ? Color.white.opacity(0.11) : Color.black.opacity(0.06)),
                        in: Circle()
                    )
                    .overlay(
                        Circle().strokeBorder(
                            onDarkSurface ? Color.white.opacity(0.16) : Color.black.opacity(0.10),
                            lineWidth: 0.75
                        )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPaused ? "Resume Geotagging" : "Pause Geotagging")
        }
    }
}

private struct FreshnessMetaView: View {
    let state: GeotagActivityAttributes.ContentState
    let isAOD: Bool

    var body: some View {
        HStack(spacing: 4) {
            if state.status == .ready, let acc = state.horizontalAccuracy, acc > 0 {
                Text("±\(Int(acc.rounded()))m")
                Text("·")
                    .foregroundStyle(.tertiary)
            }
            freshnessLabel
        }
        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
        .monospacedDigit()
        .foregroundStyle(isAOD ? .tertiary : .secondary)
        .lineLimit(1)
    }

    @ViewBuilder
    private var freshnessLabel: some View {
        if state.status == .ready {
            if let last = state.lastSync {
                if Date().timeIntervalSince(last) < 15 {
                    Text("Live")
                } else {
                    Text(last, style: .relative)
                }
            } else {
                Text("Live")
            }
        } else if let last = state.lastSync {
            Text(last, style: .relative)
        }
    }
}

// MARK: - Formatting & Palette

private enum LocationFormatter {
    static func primaryLine(for state: GeotagActivityAttributes.ContentState) -> String {
        switch state.status {
        case .bluetoothOff, .unauthorized, .paused:
            return state.status.fallbackHint
        case .searching, .connecting:
            if let place = state.placeName, !place.isEmpty { return place }
            return state.status.fallbackHint
        case .ready, .disconnected:
            if let place = state.placeName, !place.isEmpty { return place }
            if let coords = compactCoordinateLine(for: state) { return coords }
            return state.status.fallbackHint
        }
    }

    static func compactCoordinateLine(
        for state: GeotagActivityAttributes.ContentState,
        includeAltitude: Bool = true
    ) -> String? {
        guard let lat = state.latitude, let lon = state.longitude else { return nil }
        let latText = String(format: "%.5f°%@", abs(lat), lat >= 0 ? "N" : "S")
        let lonText = String(format: "%.5f°%@", abs(lon), lon >= 0 ? "E" : "W")
        if includeAltitude, let alt = state.altitude {
            return "\(latText)  \(lonText) · \(Int(alt.rounded()))m"
        }
        return "\(latText)  \(lonText)"
    }
}

private enum ActivityPalette {
    static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    static let adaptiveBannerTint = adaptive(
        light: UIColor(red: 0.98, green: 0.98, blue: 0.99, alpha: 0.88),
        dark: UIColor(red: 0.09, green: 0.09, blue: 0.105, alpha: 0.88)
    )

    static let active = adaptive(
        light: UIColor(red: 0.10, green: 0.64, blue: 0.36, alpha: 1),
        dark: UIColor(red: 0.24, green: 0.84, blue: 0.50, alpha: 1)
    )

    static let waiting = adaptive(
        light: UIColor(red: 0.84, green: 0.48, blue: 0.04, alpha: 1),
        dark: UIColor(red: 0.96, green: 0.68, blue: 0.24, alpha: 1)
    )

    static let alert = adaptive(
        light: UIColor(red: 0.84, green: 0.20, blue: 0.20, alpha: 1),
        dark: UIColor(red: 0.96, green: 0.36, blue: 0.36, alpha: 1)
    )

    static let muted = adaptive(
        light: UIColor(white: 0.43, alpha: 1),
        dark: UIColor(white: 0.60, alpha: 1)
    )

    static func tint(for status: GeotagActivityStatus) -> Color {
        switch status {
        case .ready: return active
        case .searching, .connecting, .disconnected: return waiting
        case .bluetoothOff, .unauthorized: return alert
        case .paused: return muted
        }
    }
}

// MARK: - Xcode Previews

#if DEBUG
private extension GeotagActivityAttributes {
    static var preview: GeotagActivityAttributes { GeotagActivityAttributes() }
}

private extension GeotagActivityAttributes.ContentState {
    static var previewReadyFuji: Self {
        .init(
            cameraName: "FUJIFILM X-E5",
            brand: .fujifilm,
            modelTitle: "X-E5",
            status: .ready,
            latitude: 31.20583,
            longitude: 121.44612,
            altitude: 14.2,
            horizontalAccuracy: 5.0,
            placeName: "Hengshan Rd 880, Xuhui",
            lastSync: Date(),
            syncCount: 42
        )
    }

    static var previewReadySony: Self {
        .init(
            cameraName: "SONY ILCE-7M4",
            brand: .sony,
            modelTitle: "α7 IV",
            status: .ready,
            latitude: 35.65950,
            longitude: 139.70046,
            altitude: 22.0,
            horizontalAccuracy: 4.0,
            placeName: "Shibuya Crossing, Tokyo",
            lastSync: Date(),
            syncCount: 118
        )
    }

    static var previewReadyCanon: Self {
        .init(
            cameraName: "Canon EOS R6 Mark II",
            brand: .canon,
            modelTitle: "EOS R6 II",
            status: .ready,
            latitude: 37.77493,
            longitude: -122.41942,
            altitude: 19.0,
            horizontalAccuracy: 6.0,
            placeName: "Hayes Valley, San Francisco",
            lastSync: Date(),
            syncCount: 27
        )
    }

    static var previewSearching: Self {
        .init(
            cameraName: "FUJIFILM X-E5",
            brand: .fujifilm,
            modelTitle: "X-E5",
            status: .searching,
            lastSync: Date().addingTimeInterval(-420),
            syncCount: 12
        )
    }

    static var previewConnecting: Self {
        .init(
            cameraName: "FUJIFILM X-E5",
            brand: .fujifilm,
            modelTitle: "X-E5",
            status: .connecting,
            syncCount: 12
        )
    }

    static var previewDisconnected: Self {
        .init(
            cameraName: "FUJIFILM X-E5",
            brand: .fujifilm,
            modelTitle: "X-E5",
            status: .disconnected,
            latitude: 31.20583,
            longitude: 121.44612,
            altitude: 14.2,
            placeName: "Hengshan Rd 880, Xuhui",
            lastSync: Date().addingTimeInterval(-920),
            syncCount: 42
        )
    }

    static var previewBluetoothOff: Self {
        .init(
            cameraName: "FUJIFILM X-E5",
            brand: .fujifilm,
            modelTitle: "X-E5",
            status: .bluetoothOff
        )
    }

    static var previewPaused: Self {
        .init(
            cameraName: "FUJIFILM X-E5",
            brand: .fujifilm,
            modelTitle: "X-E5",
            status: .paused,
            latitude: 31.20583,
            longitude: 121.44612,
            altitude: 14.2,
            placeName: "Hengshan Rd 880, Xuhui",
            lastSync: Date().addingTimeInterval(-1800),
            syncCount: 42
        )
    }
}

@available(iOS 17.0, *)
#Preview("Lock Screen · States & Brands", as: .content, using: GeotagActivityAttributes.preview) {
    GeotagLiveActivity()
} contentStates: {
    GeotagActivityAttributes.ContentState.previewReadyFuji
    GeotagActivityAttributes.ContentState.previewReadySony
    GeotagActivityAttributes.ContentState.previewReadyCanon
    GeotagActivityAttributes.ContentState.previewSearching
    GeotagActivityAttributes.ContentState.previewConnecting
    GeotagActivityAttributes.ContentState.previewDisconnected
    GeotagActivityAttributes.ContentState.previewBluetoothOff
    GeotagActivityAttributes.ContentState.previewPaused
}

@available(iOS 17.0, *)
#Preview("Dynamic Island · Expanded", as: .dynamicIsland(.expanded), using: GeotagActivityAttributes.preview) {
    GeotagLiveActivity()
} contentStates: {
    GeotagActivityAttributes.ContentState.previewReadyFuji
    GeotagActivityAttributes.ContentState.previewReadySony
    GeotagActivityAttributes.ContentState.previewDisconnected
    GeotagActivityAttributes.ContentState.previewPaused
    GeotagActivityAttributes.ContentState.previewBluetoothOff
}

@available(iOS 17.0, *)
#Preview("Dynamic Island · Compact", as: .dynamicIsland(.compact), using: GeotagActivityAttributes.preview) {
    GeotagLiveActivity()
} contentStates: {
    GeotagActivityAttributes.ContentState.previewReadyFuji
    GeotagActivityAttributes.ContentState.previewReadyCanon
    GeotagActivityAttributes.ContentState.previewSearching
    GeotagActivityAttributes.ContentState.previewDisconnected
    GeotagActivityAttributes.ContentState.previewPaused
    GeotagActivityAttributes.ContentState.previewBluetoothOff
}

@available(iOS 17.0, *)
#Preview("Dynamic Island · Minimal", as: .dynamicIsland(.minimal), using: GeotagActivityAttributes.preview) {
    GeotagLiveActivity()
} contentStates: {
    GeotagActivityAttributes.ContentState.previewReadyFuji
    GeotagActivityAttributes.ContentState.previewDisconnected
    GeotagActivityAttributes.ContentState.previewBluetoothOff
    GeotagActivityAttributes.ContentState.previewPaused
}
#endif
