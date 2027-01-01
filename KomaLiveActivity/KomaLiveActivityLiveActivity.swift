//
//  KomaLiveActivityLiveActivity.swift
//  KomaLiveActivity
//
//  Optical HUD Live Activity for Koma: live camera/GPS header, clean
//  borderless monospaced coordinates, Always-On Display, Smart Stack (.small),
//  and Dynamic Island views.
//

import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

struct GeotagLiveActivityWithSmartStack: Widget {
    var body: some WidgetConfiguration {
        GeotagLiveActivityConfiguration.make()
            .supplementalActivityFamilies([.small])
    }
}

private extension GeotagActivityAttributes.ContentState {
    var showsLocationDetails: Bool {
        switch status {
        case .ready, .disconnected, .searching, .connecting: return true
        case .gpsUnavailable, .bluetoothOff, .unauthorized, .paused: return false
        }
    }

    func displayQuality(isStale: Bool) -> GPSQuality? {
        guard status == .ready else { return nil }
        return isStale && lastSync != nil ? .stale : gpsQuality()
    }

    func displayTint(for quality: GPSQuality?, colorScheme: ColorScheme) -> Color {
        if quality == .stationary { return ActivityPalette.active(for: colorScheme) }
        if quality?.isWarning == true { return ActivityPalette.waiting(for: colorScheme) }
        return ActivityPalette.tint(for: status, colorScheme: colorScheme)
    }

    func statusDisplayText(for quality: GPSQuality?) -> String {
        if let quality {
            return quality.label
        }
        return status == .disconnected ? String(localized: "Camera Away") : status.label
    }

    var accuracyLabel: String? {
        guard status == .ready, let acc = horizontalAccuracy, acc > 0 else { return nil }
        return "±\(Int(acc.rounded()))m"
    }
}

private enum GeotagLiveActivityConfiguration {
    static func make() -> some WidgetConfiguration {
        ActivityConfiguration(for: GeotagActivityAttributes.self) { context in
            AdaptiveLockScreenBanner(
                state: context.state,
                quality: context.state.displayQuality(isStale: context.isStale)
            )
            .widgetURL(URL(string: "koma://camera"))
            .activityBackgroundTint(Color("LiveActivityBackground"))
            .activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { context in
            let state = context.state
            let quality = state.displayQuality(isStale: context.isStale)
            let tint = state.displayTint(for: quality, colorScheme: .dark)
            let minimalSymbol = quality == .stationary ? "leaf.fill"
                : quality?.isWarning == true ? "location.slash"
                : state.status == .ready ? "scope"
                : state.status.symbolName

            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 7) {
                        ModelChip(title: state.modelTitle, onDarkSurface: true, isAOD: false)
                        OpticalStatusLabel(
                            text: state.statusDisplayText(for: quality),
                            tint: tint,
                            isAOD: false
                        )
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    ExpandedMetaTrailing(state: state, quality: quality)
                        .padding(.trailing, 4)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(LocationFormatter.primaryLine(for: state))
                            .font(.system(size: 16.5, weight: .semibold))
                            .tracking(-0.2)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)

                        HStack(alignment: .center, spacing: 10) {
                            Text(LocationFormatter.secondaryTelemetryLine(for: state))
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)

                            Spacer(minLength: 4)

                            if state.status.supportsToggleAction {
                                PausePillButton(status: state.status)
                            }
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 6)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(tint)
                        .frame(width: 7, height: 7)
                    Text(state.compactModelLabel)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            } compactTrailing: {
                if let badge = quality?.isWarning == true ? "GPS" : state.status.compactBadge {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                } else if quality == .stationary {
                    Text("REST")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(tint)
                        .lineLimit(1)
                } else if let acc = state.accuracyLabel {
                    Text(acc)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                } else {
                    Image(systemName: "scope")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(tint)
                }
            } minimal: {
                Image(systemName: minimalSymbol)
                    .accessibilityLabel(state.statusDisplayText(for: quality))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint)
            }
            .widgetURL(URL(string: "koma://camera"))
            .keylineTint(tint)
        }
    }
}

// MARK: - Adaptive Container (Smart Stack .small vs Lock Screen)

private struct AdaptiveLockScreenBanner: View {
    @Environment(\.activityFamily) private var family
    let state: GeotagActivityAttributes.ContentState
    let quality: GPSQuality?

    var body: some View {
        switch family {
        case .small:
            SmallActivityBannerView(state: state, quality: quality)
        default:
            LockScreenBannerView(state: state, quality: quality)
        }
    }
}

// MARK: - Lock Screen Banner (Optical HUD · Clean Coordinates)

private struct LockScreenBannerView: View {
    @Environment(\.isLuminanceReduced) private var isAOD
    @Environment(\.colorScheme) private var colorScheme
    let state: GeotagActivityAttributes.ContentState
    let quality: GPSQuality?

    private var tint: Color {
        isAOD ? Color.primary.opacity(0.62) : state.displayTint(for: quality, colorScheme: colorScheme)
    }

    private var isAwayOrDimmed: Bool {
        isAOD || state.status == .disconnected
    }

    private var trailingCounterText: String? {
        if state.status == .disconnected {
            return state.hasCoordinates ? String(localized: "Last fix") : nil
        }
        if state.syncCount > 0 {
            return String(localized: "\(state.syncCount) tags")
        }
        return nil
    }

    private var trailingTelemetryNote: String? {
        if state.status == .disconnected {
            return String(localized: "Standby")
        }
        return state.accuracyLabel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Top HUD row: model badge + status + relative age | circular pause control
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    ModelChip(
                        title: state.modelTitle,
                        onDarkSurface: colorScheme == .dark,
                        isAOD: isAOD
                    )

                    OpticalStatusLabel(
                        text: state.statusDisplayText(for: quality),
                        tint: tint,
                        isAOD: isAOD
                    )

                    FreshnessAgeText(state: state, isAOD: isAOD)
                }

                Spacer(minLength: 6)

                if !isAOD, state.status.supportsToggleAction {
                    CircularPauseButton(
                        status: state.status,
                        onDarkSurface: colorScheme == .dark
                    )
                }
            }

            // Hero place headline + clean borderless coordinate line
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(LocationFormatter.primaryLine(for: state))
                        .font(.system(size: 18, weight: .semibold))
                        .tracking(-0.25)
                        .foregroundStyle(isAwayOrDimmed ? .secondary : .primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)

                    Spacer(minLength: 6)

                    if let counter = trailingCounterText {
                        Text(counter)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(isAOD ? .tertiary : .secondary)
                            .lineLimit(1)
                    }
                }

                if let coordLine = LocationFormatter.borderlessCoordinateLine(for: state) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(coordLine)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(isAOD ? .tertiary : .secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)

                        Spacer(minLength: 6)

                        if let trailing = trailingTelemetryNote {
                            Text(trailing)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(isAOD ? .tertiary : .secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(.top, 16)
        .padding(.horizontal, 16)
        .padding(.bottom, 20)
    }
}

// MARK: - Small Family (Smart Stack / Watch)

private struct SmallActivityBannerView: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: GeotagActivityAttributes.ContentState
    let quality: GPSQuality?

    private var tint: Color { state.displayTint(for: quality, colorScheme: colorScheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ModelChip(title: state.modelTitle, onDarkSurface: colorScheme == .dark, isAOD: false)

                Spacer(minLength: 4)

                OpticalStatusLabel(
                    text: state.statusDisplayText(for: quality),
                    tint: tint,
                    isAOD: false
                )
            }

            Text(LocationFormatter.primaryLine(for: state))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            if let coords = LocationFormatter.borderlessCoordinateLine(for: state, includeAltitude: false) {
                Text(coords)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

// MARK: - Optical HUD Components

private struct ModelChip: View {
    let title: String
    let onDarkSurface: Bool
    let isAOD: Bool

    var body: some View {
        Text(title)
            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
            .tracking(0.2)
            .foregroundStyle(isAOD ? .secondary : .primary)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                (onDarkSurface ? Color.white.opacity(isAOD ? 0.06 : 0.12) : Color.black.opacity(isAOD ? 0.04 : 0.08)),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
    }
}

private struct OpticalStatusLabel: View {
    let text: String
    let tint: Color
    let isAOD: Bool

    var body: some View {
        HStack(spacing: 5) {
            if isAOD {
                Circle()
                    .strokeBorder(tint, lineWidth: 1.2)
                    .frame(width: 6.5, height: 6.5)
            } else {
                Circle()
                    .fill(tint)
                    .frame(width: 6.5, height: 6.5)
            }

            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }
}

private struct FreshnessAgeText: View {
    let state: GeotagActivityAttributes.ContentState
    let isAOD: Bool

    var body: some View {
        if state.status == .ready || state.status == .disconnected,
           let measuredAt = state.fixTimestamp ?? state.lastSync {
            Text(measuredAt, style: .relative)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(isAOD ? .tertiary : .secondary)
                .lineLimit(1)
        }
    }
}

private struct ExpandedMetaTrailing: View {
    let state: GeotagActivityAttributes.ContentState
    let quality: GPSQuality?

    var body: some View {
        HStack(spacing: 4) {
            if state.status == .ready || state.status == .disconnected,
               let measuredAt = state.fixTimestamp ?? state.lastSync {
                Text(measuredAt, style: .relative)
            }
            if let acc = state.accuracyLabel {
                if state.fixTimestamp != nil || state.lastSync != nil {
                    Text("·")
                        .foregroundStyle(.tertiary)
                }
                Text(acc)
            }
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

private struct CircularPauseButton: View {
    let status: GeotagActivityStatus
    let onDarkSurface: Bool

    var body: some View {
        let isPaused = status == .paused
        Button(intent: ToggleGeotagIntent()) {
            Image(systemName: isPaused ? "play.fill" : "pause.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .background(
                    (onDarkSurface ? Color.white.opacity(0.08) : Color.black.opacity(0.05)),
                    in: Circle()
                )
                .overlay(
                    Circle().strokeBorder(
                        onDarkSurface ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                        lineWidth: 0.8
                    )
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPaused ? "Resume Geotagging" : "Pause Geotagging")
    }
}

private struct PausePillButton: View {
    let status: GeotagActivityStatus

    var body: some View {
        let isPaused = status == .paused
        Button(intent: ToggleGeotagIntent()) {
            HStack(spacing: 5) {
                Image(systemName: isPaused ? "play.fill" : "pause.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(isPaused ? String(localized: "Resume") : String(localized: "Pause"))
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Color.white.opacity(0.10), in: Capsule())
            .overlay(
                Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPaused ? "Resume Geotagging" : "Pause Geotagging")
    }
}

// MARK: - Formatting & Palette

private enum LocationFormatter {
    static func primaryLine(for state: GeotagActivityAttributes.ContentState) -> String {
        switch state.status {
        case .gpsUnavailable, .bluetoothOff, .unauthorized, .paused:
            return state.status.fallbackHint
        case .searching, .connecting:
            if let place = state.placeName, !place.isEmpty { return place }
            return state.status.fallbackHint
        case .ready, .disconnected:
            if let place = state.placeName, !place.isEmpty { return place }
            if let coords = formattedCoordinates(for: state, includeAltitude: false) { return coords }
            return state.status.fallbackHint
        }
    }

    static func borderlessCoordinateLine(
        for state: GeotagActivityAttributes.ContentState,
        includeAltitude: Bool = true
    ) -> String? {
        guard state.showsLocationDetails, state.hasCoordinates else {
            return nil
        }
        // Avoid duplicating coordinates when they are already shown as the primary line.
        if state.placeName?.isEmpty ?? true {
            if includeAltitude, let alt = state.altitude {
                return String(localized: "ALT \(Int(alt.rounded()))m")
            }
            return nil
        }
        return formattedCoordinates(for: state, includeAltitude: includeAltitude)
    }

    private static func formattedCoordinates(
        for state: GeotagActivityAttributes.ContentState,
        includeAltitude: Bool
    ) -> String? {
        guard let lat = state.latitude, let lon = state.longitude else { return nil }
        let latText = String(format: "%.4f°%@", abs(lat), lat >= 0 ? "N" : "S")
        let lonText = String(format: "%.4f°%@", abs(lon), lon >= 0 ? "E" : "W")
        if includeAltitude, let alt = state.altitude {
            return "\(latText), \(lonText) · \(Int(alt.rounded()))m"
        }
        return "\(latText), \(lonText)"
    }

    static func secondaryTelemetryLine(for state: GeotagActivityAttributes.ContentState) -> String {
        if let coords = borderlessCoordinateLine(for: state) {
            return coords
        }
        if state.status == .disconnected {
            return String(localized: "Auto-reconnect standby")
        }
        return state.status.fallbackHint
    }
}

private enum ActivityPalette {
    static func active(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.24, green: 0.84, blue: 0.50)
            : Color(red: 0.10, green: 0.60, blue: 0.34)
    }

    static func waiting(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.96, green: 0.68, blue: 0.24)
            : Color(red: 0.82, green: 0.46, blue: 0.03)
    }

    static func alert(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(red: 0.96, green: 0.36, blue: 0.36)
            : Color(red: 0.82, green: 0.19, blue: 0.19)
    }

    static func muted(for colorScheme: ColorScheme) -> Color {
        colorScheme == .dark
            ? Color(white: 0.60)
            : Color(white: 0.43)
    }

    static func tint(for status: GeotagActivityStatus, colorScheme: ColorScheme) -> Color {
        switch status {
        case .ready: return active(for: colorScheme)
        case .gpsUnavailable, .searching, .connecting, .disconnected: return waiting(for: colorScheme)
        case .bluetoothOff, .unauthorized: return alert(for: colorScheme)
        case .paused: return muted(for: colorScheme)
        }
    }
}
