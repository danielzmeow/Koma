//
//  KokoLiveActivityLiveActivity.swift
//  KokoLiveActivity
//
//  Lock screen + Dynamic Island UI for the geotag Live Activity.
//

import ActivityKit
import SwiftUI
import WidgetKit

struct GeotagLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GeotagActivityAttributes.self) { context in
            lockScreen(context.state)
                .padding()
                .activityBackgroundTint(Color.black.opacity(0.5))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.state.cameraName, systemImage: "camera.fill")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    statusBadge(context.state.isConnected)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Label(locationLine(context.state), systemImage: "mappin.and.ellipse")
                            .labelStyle(.titleAndIcon)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer()
                        lastSyncText(context.state)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Image(systemName: context.state.isConnected ? "location.fill" : "location")
                    .foregroundStyle(context.state.isConnected ? .green : .orange)
            } compactTrailing: {
                Text("\(context.state.syncCount)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            } minimal: {
                Image(systemName: "location.fill")
                    .foregroundStyle(context.state.isConnected ? .green : .orange)
            }
        }
    }

    @ViewBuilder
    private func lockScreen(_ state: GeotagActivityAttributes.ContentState) -> some View {
        let tint = state.isConnected ? Color.green : Color.orange
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.18))
                        .frame(width: 40, height: 40)
                    Image(systemName: "location.fill")
                        .font(.body)
                        .foregroundStyle(tint)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Koko · Geotagging")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(state.cameraName)
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer()
                statusBadge(state.isConnected)
            }

            Divider().overlay(Color.white.opacity(0.12))

            // Primary: the human-readable place.
            HStack(spacing: 6) {
                Image(systemName: "mappin.and.ellipse")
                    .foregroundStyle(tint)
                Text(locationLine(state))
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer()
            }

            // Secondary detail: sync count, coordinates (if a place is shown), last sync.
            HStack(spacing: 12) {
                Label("\(state.syncCount)", systemImage: "arrow.triangle.2.circlepath")
                if state.placeName != nil, let coords = coordinateString(state) {
                    Text(coords).monospacedDigit()
                }
                Spacer()
                Label {
                    lastSyncText(state)
                } icon: {
                    Image(systemName: "clock")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }

    private func statusBadge(_ connected: Bool) -> some View {
        Label(connected ? "Tagging" : "Waiting",
              systemImage: connected ? "checkmark.circle.fill" : "clock")
            .labelStyle(.titleAndIcon)
            .font(.caption2.bold())
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(connected ? .green : .orange)
            .background((connected ? Color.green : Color.orange).opacity(0.2))
            .clipShape(Capsule())
    }

    // MARK: Location formatting

    /// The primary location string: place name, else coordinates, else a hint.
    private func locationLine(_ state: GeotagActivityAttributes.ContentState) -> String {
        if let place = state.placeName, !place.isEmpty { return place }
        if let coords = coordinateString(state) { return coords }
        return state.isConnected ? "Locating…" : "Waiting for fix…"
    }

    private func coordinateString(_ state: GeotagActivityAttributes.ContentState) -> String? {
        guard let lat = state.latitude, let lon = state.longitude else { return nil }
        return String(format: "%.4f, %.4f", lat, lon)
    }

    /// Self-updating relative time so the card stays fresh between pushes.
    @ViewBuilder
    private func lastSyncText(_ state: GeotagActivityAttributes.ContentState) -> some View {
        if let last = state.lastSync {
            Text(last, style: .relative) + Text(" ago")
        } else {
            Text("—")
        }
    }
}
