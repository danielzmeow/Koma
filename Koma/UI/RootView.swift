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
    // Hold a plain reference so AppModel broadcasts never re-evaluate the root
    // UIViewControllerRepresentable tab scaffold; each tab and the accessory bar
    // observe only the state they need.
    private let model = AppModel.shared
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    @State private var selection: KomaTab = UIDevice.current.userInterfaceIdiom == .pad ? .transfer : .camera
    @State private var showingPairingSheet = false
    @State private var showingManualWifiSheet = false
    @State private var manualSSID = ""
    @State private var manualPassword = ""

    var body: some View {
        Group {
            if isPad {
                KomaSplitRootView(model: model, selectedTab: $selection)
            } else {
                NativeTabContainer(
                    selection: $selection,
                    cameraView: HomeView(selection: $selection).environmentObject(model),
                    transferView: TransferView(transfer: model.transfer, camera: model.camera).environmentObject(model),
                    studioView: StudioView().environmentObject(model),
                    settingsView: SettingsView().environmentObject(model),
                    accessoryView: CameraStatusAccessoryBar(
                        selection: $selection,
                        onOpenManualWifi: { showingManualWifiSheet = true },
                        onOpenPairing: { showingPairingSheet = true }
                    )
                    .environmentObject(model)
                )
                .ignoresSafeArea()
            }
        }
        .tint(.primary)
        .sheet(isPresented: Binding(
            get: { !isPad && showingPairingSheet },
            set: { showingPairingSheet = $0 }
        )) {
            PairingView()
        }
        .sheet(isPresented: Binding(
            get: { !isPad && showingManualWifiSheet },
            set: { showingManualWifiSheet = $0 }
        )) {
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
            default: selection = isPad ? .transfer : .camera
            }
        }
    }
}
