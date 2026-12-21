//
//  RootView.swift
//  Koma
//
//  Root 4-tab scaffold: Camera, Transfer, Studio, Settings.
//

import SwiftUI
import UIKit

enum KomaTab: Hashable {
    case camera, transfer, studio, settings
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selection: KomaTab = .camera
    @State private var showingPairingSheet = false
    @State private var showingManualWifiSheet = false
    @State private var manualSSID = ""
    @State private var manualPassword = ""
    #if DEBUG
    @State private var debugColorScheme: ColorScheme? = nil
    #endif

    var body: some View {
        NativeTabContainer(
            selection: $selection,
            cameraView: HomeView(selection: $selection),
            transferView: TransferView(),
            studioView: StudioView(),
            settingsView: SettingsView(),
            accessoryView: CameraStatusAccessoryBar(
                selection: $selection,
                onOpenManualWifi: { showingManualWifiSheet = true },
                onOpenPairing: { showingPairingSheet = true }
            )
            .environmentObject(model)
        )
        .ignoresSafeArea()
        .tint(.primary)
        .sheet(isPresented: $showingPairingSheet) {
            PairingView()
        }
        .sheet(isPresented: $showingManualWifiSheet) {
            NavigationStack {
                Form {
                    Section("Camera Wi-Fi") {
                        TextField("SSID (optional if joined)", text: $manualSSID)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        SecureField("Password (optional)", text: $manualPassword)
                    }
                    Section {
                        Button("Connect") {
                            showingManualWifiSheet = false
                            model.transfer.selectedRoute = .wifi
                            model.startWifiTransfer(
                                skipBLEWake: true,
                                manualSSID: manualSSID.isEmpty ? nil : manualSSID,
                                manualPassword: manualPassword
                            )
                        }
                        .font(.headline)
                    }
                }
                .scrollContentBackground(.hidden)
                .background(KomaBackground())
                .navigationTitle("Manual Wi-Fi")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingManualWifiSheet = false }
                    }
                }
            }
            .presentationDetents([.medium])
        }
        .onOpenURL { url in
            guard url.scheme == "koma" else { return }
            switch url.host {
            case "transfer": selection = .transfer
            case "studio": selection = .studio
            case "settings": selection = .settings
            default: selection = .camera
            }
        }
        #if DEBUG
        .preferredColorScheme(debugColorScheme)
        .overlay(alignment: .bottomTrailing) {
            debugScenarioMenu
                .padding(.trailing, 16)
                .padding(.bottom, 18)
        }
        #endif
    }

    #if DEBUG
    private var debugScenarioMenu: some View {
        Menu {
            Section("Appearance") {
                Button {
                    debugColorScheme = nil
                } label: {
                    if debugColorScheme == nil { Label("System", systemImage: "checkmark") }
                    else { Text("System") }
                }
                Button {
                    debugColorScheme = .light
                } label: {
                    if debugColorScheme == .light { Label("Light Mode", systemImage: "checkmark") }
                    else { Text("Light Mode") }
                }
                Button {
                    debugColorScheme = .dark
                } label: {
                    if debugColorScheme == .dark { Label("Dark Mode", systemImage: "checkmark") }
                    else { Text("Dark Mode") }
                }
            }
            Section("Preview State") {
                ForEach(DebugScenario.allCases) { scenario in
                    Button {
                        model.applyDebugScenario(scenario)
                    } label: {
                        if model.debugScenario == scenario {
                            Label(scenario.rawValue, systemImage: "checkmark")
                        } else {
                            Text(scenario.rawValue)
                        }
                    }
                }
            }
            Section("Actions") {
                Button {
                    if model.transfer.hasSampleFrames {
                        model.transfer.clearSampleFrames()
                    } else {
                        model.transfer.loadSampleFrames()
                    }
                } label: {
                    Label(
                        model.transfer.hasSampleFrames ? "Clear Sample Frames" : "Load Sample Frames (6)",
                        systemImage: model.transfer.hasSampleFrames ? "photo.badge.minus" : "photo.stack"
                    )
                }
                Button {
                    model.debugTriggerSyncPulse()
                } label: {
                    Label("Simulate Sync (+1)", systemImage: "location.fill")
                }
                Button {
                    model.debugToggleLocationAuth()
                } label: {
                    Label(
                        model.location.authorization == .authorizedAlways
                            ? "GPS Auth → While Using"
                            : "GPS Auth → Always",
                        systemImage: "lock.shield"
                    )
                }
            }
        } label: {
            Image(systemName: "ladybug.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(model.debugScenario == .live ? Color.primary : Color.komaWaiting)
                .frame(width: 32, height: 32)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.komaHairline, lineWidth: 0.75))
        }
    }
    #endif
}
