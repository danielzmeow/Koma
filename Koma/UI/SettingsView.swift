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

    var body: some View {
        NavigationStack {
            Form {
                Section {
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
                } header: {
                    Text("Status")
                } footer: {
                    Text("When off, Koma stands down — no Bluetooth, no location — until you turn it back on. While on, location runs only when your camera is connected; reconnection is handled by CoreBluetooth.")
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
                    LabeledContent("Library Folder", value: "On My iPhone / Koma")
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

                Section {
                    TextField("Name shown on camera", text: $identityName)
                        .onSubmit { PairedCameraStore.identityName = identityName }
                } header: {
                    Text("Identity")
                } footer: {
                    Text("Used for both Bluetooth registration and Wi-Fi PTP/IP client handshake.")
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
                    Text("Carries GPS speed in the spare packet bytes. Only some bodies read it.")
                }

                Section("About") {
                    LabeledContent("App", value: "Koma")
                    LabeledContent("Bundle ID", value: Bundle.main.bundleIdentifier ?? "net.danielz.Koma")
                    LabeledContent("Version", value: appVersion)
                }
            }
            .scrollContentBackground(.hidden)
            .background(KomaBackground())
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
            Text("You will need to pair again to resume automatic GPS tagging and BLE Wi-Fi wake.")
        }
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
