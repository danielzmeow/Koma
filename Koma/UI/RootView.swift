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
        ZStack {
            if isPad {
                KomaSplitRootView(model: model, selectedTab: $selection)
            } else {
                NativeTabContainer(
                    selection: $selection,
                    cameraView: HomeView(selection: $selection).environmentObject(model),
                    transferView: TransferView(
                        transfer: model.transfer,
                        camera: model.camera,
                        onOpenManualWifi: { showingManualWifiSheet = true }
                    ).environmentObject(model),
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
        .background {
            KomaGlobalNoticeObserver(studio: model.studio, transfer: model.transfer)
        }
        .komaToastHost()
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
                            selection = .transfer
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

/// Zero-layout observer hosted at `RootView` so `NativeTabContainer` never re-evaluates
/// on service broadcasts while every iPhone tab and iPad split destination receives notices once.
private struct KomaGlobalNoticeObserver: View {
    @ObservedObject var studio: CameraStudioService
    @ObservedObject var transfer: PhotoTransferService
    @State private var promptDelayTask: Task<Void, Never>?
    @State private var activePromptNoticeID: UUID?

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                scheduleCameraPrompt(transfer.cameraPrompt)
            }
            .onDisappear {
                dismissActivePromptNotice()
            }
            .onChange(of: studio.lastSlotReportEventID) { _, eventID in
                guard eventID != nil else { return }
                KomaNoticeCenter.shared.showSlotReports(studio.lastSlotReports)
            }
            .onChange(of: studio.slotNoticeEventID) { _, eventID in
                guard eventID != nil else { return }
                KomaNoticeCenter.shared.showSlotNotice(from: studio)
            }
            .onChange(of: studio.rawConvErrorEventID) { _, eventID in
                guard eventID != nil, let err = studio.rawConvError, !err.isEmpty else { return }
                KomaNoticeCenter.shared.showError(err)
                studio.clearRawConvError()
            }
            .onChange(of: studio.rawConvNoticeEventID) { _, eventID in
                guard eventID != nil, let notice = studio.rawConvNotice, !notice.isEmpty else { return }
                KomaNoticeCenter.shared.showWarning(notice, duration: .seconds(5.0))
            }
            .onChange(of: studio.lookErrorEventID) { _, eventID in
                guard eventID != nil, let err = studio.lookError, !err.isEmpty else { return }
                KomaNoticeCenter.shared.showError(err)
                studio.clearLookError()
            }
            .onChange(of: studio.bleBackupEventID) { _, eventID in
                guard eventID != nil else { return }
                if let err = studio.bleBackupError, !err.isEmpty {
                    KomaNoticeCenter.shared.showError(err)
                    studio.clearBLEBackupError()
                } else if let status = studio.bleBackupStatus, !status.isEmpty, !studio.isBackingUpBLE {
                    KomaNoticeCenter.shared.showSuccess(status)
                }
            }
            .onChange(of: transfer.resultEventID) { _, eventID in
                guard eventID != nil, !transfer.isCameraGalleryPresented else { return }
                KomaNoticeCenter.shared.showTransferResult(for: transfer)
            }
            .onChange(of: transfer.cameraPrompt) { _, newPrompt in
                scheduleCameraPrompt(newPrompt)
            }
            .onChange(of: transfer.isCameraGalleryPresented) { _, presented in
                if presented {
                    dismissActivePromptNotice()
                } else {
                    scheduleCameraPrompt(transfer.cameraPrompt)
                }
            }
    }

    private func scheduleCameraPrompt(_ prompt: String?) {
        dismissActivePromptNotice()
        guard let prompt, !prompt.isEmpty, !transfer.isCameraGalleryPresented else { return }

        // Only surface camera confirmation prompts if the camera actually waits
        // for user input (> 1.5s), avoiding transient flashes during fast handshakes.
        promptDelayTask = Task {
            do {
                try await Task.sleep(for: .seconds(1.5))
            } catch {
                return
            }
            guard !Task.isCancelled,
                  transfer.cameraPrompt == prompt,
                  !transfer.isCameraGalleryPresented else { return }
            let id = UUID()
            activePromptNoticeID = id
            KomaNoticeCenter.shared.post(
                KomaNotice(
                    id: id,
                    tone: .warning,
                    title: prompt,
                    duration: nil,
                    dismissible: false
                )
            )
        }
    }

    private func dismissActivePromptNotice() {
        promptDelayTask?.cancel()
        promptDelayTask = nil
        if let id = activePromptNoticeID {
            activePromptNoticeID = nil
            KomaNoticeCenter.shared.dismiss(id: id)
        }
    }
}
