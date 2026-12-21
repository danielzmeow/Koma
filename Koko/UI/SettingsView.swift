//
//  SettingsView.swift
//  Koko
//
//  The "Settings" tab: device identity, location access, experimental options
//  and app info.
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

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Koko Active", isOn: $backgroundActive)
                        .tint(.green)
                        .onChange(of: backgroundActive) { value in
                            if model.isBackgroundActive != value {
                                model.setBackgroundActive(value)
                            }
                        }
                        .onChange(of: model.isBackgroundActive) { value in
                            if backgroundActive != value {
                                backgroundActive = value
                            }
                        }
                } header: {
                    Text("Status")
                } footer: {
                    Text("When off, Koko fully stops — no Bluetooth, no location — until you turn it back on. While on, location runs only when your camera is connected; reconnection is handled over Bluetooth, so it still wakes up when the camera does.")
                }

                Section("Location") {
                    LabeledContent("Access", value: authorizationLabel)
                    if model.location.authorization != .authorizedAlways {
                        Button(locationActionTitle, action: handleLocationButton)
                    }
                }

                Section("Cameras") {
                    if let paired = model.camera.pairedCamera {
                        LabeledContent("Paired", value: paired.displayName)
                        LabeledContent("Link", value: paired.connectionDescription)
                        Button("Forget Camera", role: .destructive) {
                            confirmingForget = true
                        }
                    }
                    NavigationLink {
                        SupportedDevicesView()
                    } label: {
                        LabeledContent("Supported Cameras", value: supportedSummary)
                    }
                }

                Section("Identity") {
                    TextField("Name shown on camera", text: $identityName)
                        .onSubmit { PairedCameraStore.identityName = identityName }
                }

                Section {
                    Toggle("Write speed into geotag", isOn: $writesSpeed)
                        .tint(.green)
                        .onChange(of: writesSpeed) { value in
                            PairedCameraStore.writesSpeed = value
                        }
                } header: {
                    Text("Experimental")
                } footer: {
                    Text("Carries GPS speed in the spare packet bytes. Only some bodies read it.")
                }

                Section("About") {
                    LabeledContent("Version", value: appVersion)
                }
            }
            .scrollContentBackground(.hidden)
            .background(KokoBackground())
            .navigationTitle("Settings")
        }
        .onDisappear { PairedCameraStore.identityName = identityName }
        .confirmationDialog(
            "Forget \(model.camera.pairedCamera?.displayName ?? "Camera")?",
            isPresented: $confirmingForget,
            titleVisibility: .visible
        ) {
            Button("Forget Camera", role: .destructive) {
                model.forgetCamera()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You will need to pair again to resume automatic GPS tagging.")
        }
    }

    private var supportedSummary: String {
        SupportedDevices.all.map(\.brand.displayName).joined(separator: ", ")
    }

    private var authorizationLabel: String {
        switch model.location.authorization {
        case .authorizedAlways: return "Always"
        case .authorizedWhenInUse: return "While Using"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        case .notDetermined: return "Not Set"
        @unknown default: return "Unknown"
        }
    }

    private var locationActionTitle: String {
        switch model.location.authorization {
        case .denied, .restricted: return "Open Settings"
        case .authorizedWhenInUse:
            return PairedCameraStore.hasAskedAlways ? "Allow Always in Settings" : "Allow Always"
        default: return "Grant Access"
        }
    }

    private func handleLocationButton() {
        switch model.location.authorization {
        case .denied, .restricted:
            openAppSettings()
        case .authorizedWhenInUse:
            // iOS only ever shows the "upgrade to Always" prompt once. After
            // that, requestAlwaysAuthorization() is silently ignored, so fall
            // back to deep-linking into Settings.
            if PairedCameraStore.hasAskedAlways {
                openAppSettings()
            } else {
                PairedCameraStore.hasAskedAlways = true
                model.requestLocationPermission()
            }
        default: // notDetermined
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
