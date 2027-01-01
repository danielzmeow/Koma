//
//  SettingsView.swift
//  Koma
//
//  The "Settings" tab: background geotag switch, camera & location prefs,
//  appearance, Demo Mode, acknowledgements, and app info with clean iOS
//  iconography and grouped visual hierarchy.
//

import CoreLocation
import FujiKit
import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    @Environment(\.komaIsInSplitView) private var isInSplitView

    @State private var identityName = PairedCameraStore.identityName
    @State private var writesSpeed = PairedCameraStore.writesSpeed
    @State private var confirmingForget = false
    @State private var currentAppIcon: KomaAppIcon = .current

    @AppStorage("cameraFinish") private var cameraFinish = "automatic"

    private var isPad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    var body: some View {
        Group {
            if isInSplitView {
                activeSettingsForm
            } else {
                NavigationStack {
                    activeSettingsForm
                }
            }
        }
        .onAppear { currentAppIcon = .current }
        .onDisappear {
            if !isPad {
                PairedCameraStore.identityName = identityName
            }
        }
        .confirmationDialog(
            "Forget \(model.camera.pairedCamera?.displayName ?? String(localized: "Camera"))?",
            isPresented: Binding(
                get: { !isPad && confirmingForget },
                set: { confirmingForget = $0 }
            ),
            titleVisibility: .visible
        ) {
            Button("Forget Camera", role: .destructive) {
                model.forgetCamera()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You will need to pair again to resume automatic GPS tagging and BLE Wi-Fi wake.")
        }
    }

    @ViewBuilder
    private var activeSettingsForm: some View {
        if isPad {
            iPadSettingsForm
        } else {
            settingsForm
        }
    }

    private var iPadSettingsForm: some View {
        Form {
            // MARK: - Library & Photos
            Section("Library & Photos") {
                LabeledContent {
                    Text(String(localized: "On My iPad / Koma"))
                        .foregroundStyle(.secondary)
                } label: {
                    SettingsRowLabel(title: "Storage", icon: "folder.fill", color: .cyan)
                }

                Toggle(isOn: Binding(
                    get: { model.transfer.autoSaveToPhotos },
                    set: { model.transfer.autoSaveToPhotos = $0 }
                )) {
                    SettingsRowLabel(title: "Auto-Save to Photos", icon: "photo.on.rectangle.angled", color: .pink)
                }
                .tint(.green)

                Button {
                    model.transfer.reloadLibrary()
                    KomaNoticeCenter.shared.showInfo(String(localized: "Library reloaded"))
                } label: {
                    SettingsRowLabel(title: "Reload Library", icon: "arrow.clockwise", color: .blue)
                }

                Toggle(isOn: Binding(
                    get: { model.isDemoMode },
                    set: { model.setDemoMode($0) }
                )) {
                    SettingsRowLabel(
                        title: "Demo Mode",
                        subtitle: "Sample frames & C1–C7 recipes",
                        icon: "sparkles",
                        color: .indigo
                    )
                }
                .tint(.indigo)
            }

            // MARK: - iCloud
            iCloudSyncSection

            // MARK: - Appearance
            appearanceSection

            // MARK: - Acknowledgements & About
            acknowledgementsSection
            aboutSection
        }
        .scrollContentBackground(.hidden)
        .background(KomaBackground())
        .komaNavTitle("Settings")
    }

    private var settingsForm: some View {
        Form {
                // MARK: - Koma Active & Demo Mode
                Section {
                    Toggle(isOn: Binding(
                        get: { model.isBackgroundActive },
                        set: { model.setBackgroundActive($0) }
                    )) {
                        SettingsRowLabel(
                            title: "Koma Active",
                            subtitle: model.isBackgroundActive ? "Background geotagging enabled" : "Paused",
                            icon: "dot.radiowaves.left.and.right",
                            color: .komaActive
                        )
                    }
                    .tint(.green)

                    if model.camera.pairedCamera != nil {
                        if model.areLiveActivitiesEnabled {
                            Toggle(isOn: Binding(
                                get: { model.isLiveActivityRunning },
                                set: { model.setLiveActivityEnabled($0) }
                            )) {
                                SettingsRowLabel(
                                    title: "Live Activity",
                                    subtitle: liveActivitySubtitle,
                                    icon: "platter.filled.top.iphone",
                                    color: .blue
                                )
                            }
                            .tint(.green)
                            .disabled(!model.isBackgroundActive)
                        } else {
                            Button(action: openAppSettings) {
                                HStack {
                                    SettingsRowLabel(
                                        title: "Live Activity",
                                        subtitle: "Disabled in iOS Settings",
                                        icon: "platter.filled.top.iphone",
                                        color: .secondary
                                    )
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { model.isDemoMode },
                        set: { model.setDemoMode($0) }
                    )) {
                        SettingsRowLabel(
                            title: "Demo Mode",
                            subtitle: "Simulated camera, frames & slots",
                            icon: "sparkles",
                            color: .indigo
                        )
                    }
                    .tint(.indigo)
                }

                // MARK: - Camera
                Section("Camera") {
                    if let paired = model.camera.pairedCamera {
                        LabeledContent {
                            Text(paired.displayName)
                                .foregroundStyle(.secondary)
                        } label: {
                            SettingsRowLabel(title: "Paired", icon: "camera.fill", color: .primary)
                        }

                        LabeledContent {
                            Text(paired.connectionDescription)
                                .foregroundStyle(.secondary)
                        } label: {
                            SettingsRowLabel(title: "Link", icon: "lock.shield.fill", color: .komaActive)
                        }

                        if let fw = model.camera.firmwareVersion {
                            LabeledContent {
                                Text(fw)
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            } label: {
                                SettingsRowLabel(title: "Firmware", icon: "cpu", color: .gray)
                            }
                        }

                        Button(role: .destructive) {
                            confirmingForget = true
                        } label: {
                            SettingsRowLabel(title: "Forget Camera", icon: "trash.fill", color: .komaAlert, titleColor: .komaAlert)
                        }
                    }

                    NavigationLink {
                        SupportedDevicesView()
                    } label: {
                        SettingsRowLabel(title: "Supported Cameras", icon: "camera.on.rectangle.fill", color: .blue)
                    }

                    NavigationLink {
                        ActivityView(logStore: model.activityLog)
                    } label: {
                        LabeledContent {
                            ActivityLogCountText(logStore: model.activityLog)
                        } label: {
                            SettingsRowLabel(title: "Activity Log", icon: "list.bullet.rectangle.portrait.fill", color: .orange)
                        }
                    }
                }

                // MARK: - Location & Transfer
                Section {
                    LabeledContent {
                        Text(authorizationLabel)
                            .foregroundStyle(.secondary)
                    } label: {
                        SettingsRowLabel(title: "Location Access", icon: "location.fill", color: .blue)
                    }

                    if model.camera.state == .ready, model.location.authorization != .authorizedAlways {
                        Button(locationActionTitle, action: handleLocationButton)
                            .foregroundStyle(.blue)
                    }

                    Toggle(isOn: Binding(
                        get: { model.transfer.autoSaveToPhotos },
                        set: { model.transfer.autoSaveToPhotos = $0 }
                    )) {
                        SettingsRowLabel(title: "Auto-Save to Photos", icon: "photo.on.rectangle.angled", color: .pink)
                    }
                    .tint(.green)

                    NavigationLink {
                        CameraWifiPasswordView(transfer: model.transfer)
                    } label: {
                        LabeledContent {
                            if let ssid = model.transfer.activeOrLastWifiCredentials?.ssid {
                                Text(ssid)
                                    .font(.subheadline.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        } label: {
                            SettingsRowLabel(
                                title: "Camera Wi-Fi",
                                subtitle: "Hotspot name & password",
                                icon: "wifi",
                                color: .blue
                            )
                        }
                    }

                    LabeledContent {
                        Text(
                            UIDevice.current.userInterfaceIdiom == .pad
                                ? String(localized: "On My iPad / Koma")
                                : String(localized: "On My iPhone / Koma")
                        )
                        .foregroundStyle(.secondary)
                    } label: {
                        SettingsRowLabel(title: "Library Folder", icon: "folder.fill", color: .cyan)
                    }
                } header: {
                    Text("Location & Transfer")
                } footer: {
                    if model.camera.state != .ready {
                        Text("Location is only requested while a camera is connected.")
                    }
                }

                // MARK: - iCloud
                iCloudSyncSection

                // MARK: - Appearance
                appearanceSection

                // MARK: - Advanced
                Section {
                    HStack(spacing: 12) {
                        SettingsIconBadge(icon: "person.text.rectangle.fill", color: .teal)
                        TextField("Name shown on camera", text: $identityName)
                            .onSubmit { PairedCameraStore.identityName = identityName }
                    }

                    Toggle(isOn: $writesSpeed) {
                        SettingsRowLabel(title: "Write speed into geotag", icon: "speedometer", color: .orange)
                    }
                    .tint(.green)
                    .onChange(of: writesSpeed) { _, value in
                        PairedCameraStore.writesSpeed = value
                    }
                } header: {
                    Text("Advanced")
                } footer: {
                    Text("Camera name takes effect the next time you pair. Speed geotagging is supported by select cameras only.")
                }

                // MARK: - Acknowledgements & About
                acknowledgementsSection
                aboutSection
            }
            .scrollContentBackground(.hidden)
            .background(KomaBackground())
            .komaNavTitle("Settings")
    }

    private var iCloudSyncSection: some View {
        Section("iCloud") {
            Toggle(isOn: Binding(
                get: { model.studio.isICloudSyncEnabled },
                set: { model.studio.setICloudSyncEnabled($0) }
            )) {
                HStack(spacing: 12) {
                    SettingsIconBadge(icon: "icloud.fill", color: .blue)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("Recipe Sync")
                        Text(model.studio.recipeSyncStatus.shortStatusText)
                            .font(.caption)
                            .foregroundStyle(model.studio.recipeSyncStatus.isWarning ? Color.komaWaiting : .secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
            .tint(.green)

            if model.studio.isICloudSyncEnabled {
                Button {
                    model.studio.syncRecipesNow()
                } label: {
                    HStack {
                        SettingsRowLabel(title: "Sync Now", icon: "arrow.clockwise.icloud.fill", color: .blue)
                        Spacer()
                        if model.studio.recipeSyncStatus.isSyncing {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(model.studio.recipeSyncStatus.isSyncing)
            }
        }
    }

    private var appearanceSection: some View {
        Section("Appearance") {
            if !isPad {
                Picker(selection: $cameraFinish) {
                    Text("Automatic").tag("automatic")
                    Text("Silver & Black").tag("silver")
                    Text("Black").tag("black")
                } label: {
                    SettingsRowLabel(title: "Camera Finish", icon: "paintpalette.fill", color: .purple)
                }
            }

            NavigationLink {
                AppIconPickerView()
            } label: {
                HStack(spacing: 12) {
                    Image(currentAppIcon.previewAssetName)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(width: 28, height: 28)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.komaHairline, lineWidth: 0.5)
                        )
                    Text("App Icon")
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(currentAppIcon.title)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var acknowledgementsSection: some View {
        Section("Acknowledgements") {
            Link(destination: URL(string: "https://github.com/missuo/Koko")!) {
                HStack(spacing: 12) {
                    SettingsIconBadge(icon: "location.north.line.fill", color: .komaActive)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Koko")
                            .foregroundStyle(.primary)
                        Text("BLE Geotagging & Live Activity")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }

            Link(destination: URL(string: "https://github.com/maam00/fujikit")!) {
                HStack(spacing: 12) {
                    SettingsIconBadge(icon: "film.stack.fill", color: .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("FujiKit")
                            .foregroundStyle(.primary)
                        Text("Wi-Fi / USB-C Transfer & Studio SDK")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    private var aboutSection: some View {
        Section {
            HStack(spacing: 14) {
                Image(currentAppIcon.previewAssetName)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Color.komaHairline, lineWidth: 0.5)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text("Koma")
                        .font(.headline)
                    Text("Version \(appVersion)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(Bundle.main.bundleIdentifier ?? "net.danielz.Koma")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
                Spacer()
            }
            .padding(.vertical, 4)
        }
    }

    private var liveActivitySubtitle: LocalizedStringKey {
        if !model.isBackgroundActive {
            return "Off while Koma is paused"
        }
        return model.isLiveActivityRunning
            ? "Showing on Lock Screen & Dynamic Island"
            : "Off · Turn on to show while tagging"
    }

    private var authorizationLabel: String {
        switch model.location.authorization {
        case .authorizedAlways: return String(localized: "Always")
        case .authorizedWhenInUse: return String(localized: "While Using")
        case .denied: return String(localized: "Denied")
        case .restricted: return String(localized: "Restricted")
        case .notDetermined: return String(localized: "Not Set")
        @unknown default: return String(localized: "Unknown")
        }
    }

    private var locationActionTitle: String {
        switch model.location.authorization {
        case .denied, .restricted: return String(localized: "Open Settings")
        case .authorizedWhenInUse:
            return PairedCameraStore.hasAskedAlways
                ? String(localized: "Allow Always in Settings")
                : String(localized: "Allow Always")
        default: return String(localized: "Grant Access")
        }
    }

    private func handleLocationButton() {
        switch model.location.authorization {
        case .denied, .restricted:
            openAppSettings()
        case .authorizedWhenInUse:
            if PairedCameraStore.hasAskedAlways {
                openAppSettings()
            } else {
                PairedCameraStore.hasAskedAlways = true
                model.requestLocationPermission()
            }
        default:
            model.requestLocationPermission()
        }
    }

    private func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }
}

// MARK: - Settings Row Components

private struct ActivityLogCountText: View {
    @ObservedObject var logStore: ActivityLogStore

    var body: some View {
        Text("\(logStore.lines.count)")
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }
}

private struct SettingsIconBadge: View {
    let icon: String
    let color: Color

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 28, height: 28)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

private struct SettingsRowLabel: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey? = nil
    let icon: String
    let color: Color
    var titleColor: Color = .primary

    var body: some View {
        HStack(spacing: 12) {
            SettingsIconBadge(icon: icon, color: color)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .foregroundStyle(titleColor)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
