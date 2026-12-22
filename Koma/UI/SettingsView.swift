//
//  SettingsView.swift
//  Koma
//
//  The "Settings" tab: background geotag switch, location & transfer prefs,
//  paired Fujifilm camera info, activity log, and app info.
//

import CoreLocation
import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL

    @State private var identityName = PairedCameraStore.identityName
    @State private var writesSpeed = PairedCameraStore.writesSpeed
    @State private var backgroundActive = PairedCameraStore.backgroundActive
    @State private var confirmingForget = false
    @State private var currentAppIcon: KomaAppIcon = .current

    @AppStorage("cameraFinish") private var cameraFinish = "automatic"

    var body: some View {
        NavigationStack {
            Form {
                Section("Status") {
                    Toggle("Koma Active", isOn: $backgroundActive)
                        .tint(.green)
                        .onChange(of: backgroundActive) { _, value in
                            if model.isBackgroundActive != value {
                                model.setBackgroundActive(value)
                            }
                        }
                        .onChange(of: model.isBackgroundActive) { _, value in
                            if backgroundActive != value {
                                backgroundActive = value
                            }
                        }
                }

                Section("Location") {
                    LabeledContent("Access", value: authorizationLabel)
                    if model.location.authorization != .authorizedAlways {
                        Button(locationActionTitle, action: handleLocationButton)
                    }
                }

                Section("Transfer") {
                    Toggle("Auto-Save to Photos", isOn: Binding(
                        get: { model.transfer.autoSaveToPhotos },
                        set: { model.transfer.autoSaveToPhotos = $0 }
                    ))
                        .tint(.green)
                    LabeledContent("Library Folder", value: String(localized: "On My iPhone / Koma"))
                }

                Section("Camera") {
                    if let paired = model.camera.pairedCamera {
                        LabeledContent("Paired", value: paired.displayName)
                        LabeledContent("Link", value: paired.connectionDescription)
                        if let fw = model.camera.firmwareVersion {
                            LabeledContent("Firmware", value: fw)
                        }
                        Button("Forget Camera", role: .destructive) {
                            confirmingForget = true
                        }
                    }
                    NavigationLink {
                        SupportedDevicesView()
                    } label: {
                        LabeledContent("Supported Cameras", value: "Fujifilm X & GFX")
                    }
                    NavigationLink {
                        ActivityView()
                    } label: {
                        LabeledContent("Activity Log", value: "\(model.logLines.count)")
                    }
                }

                Section("Identity") {
                    TextField("Name shown on camera", text: $identityName)
                        .onSubmit { PairedCameraStore.identityName = identityName }
                }

                Section {
                    Toggle("Write speed into geotag", isOn: $writesSpeed)
                        .tint(.green)
                        .onChange(of: writesSpeed) { _, value in
                            PairedCameraStore.writesSpeed = value
                        }
                } header: {
                    Text("Experimental")
                } footer: {
                    Text("Supported by select cameras only.")
                }

                Section("Acknowledgements") {
                    Link(destination: URL(string: "https://github.com/missuo/Koko")!) {
                        HStack {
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
                        HStack {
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

                Section("Appearance") {
                    Picker("Camera Finish", selection: $cameraFinish) {
                        Text("Automatic").tag("automatic")
                        Text("Silver & Black").tag("silver")
                        Text("Black").tag("black")
                    }
                    NavigationLink {
                        AppIconPickerView()
                    } label: {
                        HStack(spacing: 12) {
                            Image(currentAppIcon.previewAssetName)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(1, contentMode: .fit)
                                .frame(width: 30, height: 30)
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

                Section("About") {
                    LabeledContent("App", value: "Koma")
                    LabeledContent("Bundle ID", value: Bundle.main.bundleIdentifier ?? "net.danielz.Koma")
                    LabeledContent("Version", value: appVersion)
                }
            }
            .scrollContentBackground(.hidden)
            .background(KomaBackground())
            .komaNavTitle("Settings")
        }
        .onAppear { currentAppIcon = .current }
        .onDisappear { PairedCameraStore.identityName = identityName }
        .confirmationDialog(
            "Forget \(model.camera.pairedCamera?.displayName ?? String(localized: "Camera"))?",
            isPresented: $confirmingForget,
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
