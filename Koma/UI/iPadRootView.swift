//
//  iPadRootView.swift
//  Koma
//
//  Regular-width iPadOS NavigationSplitView root scaffold featuring a grouped
//  sidebar, live hardware status footer, keyboard shortcuts, and seamless
//  synchronization with KomaTab for deep links and compact/regular transitions.
//

import FujiKit
import SwiftUI
import UIKit

enum KomaSidebarDestination: String, Hashable, Identifiable, CaseIterable {
    case camera
    case transfer
    case journal
    case recipes
    case rawLab
    case filmStats
    case backup
    case settings

    var id: String { rawValue }

    var correspondingTab: KomaTab {
        switch self {
        case .camera: return .camera
        case .transfer, .journal: return .transfer
        case .recipes, .rawLab, .filmStats, .backup: return .studio
        case .settings: return .settings
        }
    }

    static func defaultDestination(for tab: KomaTab) -> KomaSidebarDestination {
        switch tab {
        case .camera: return .camera
        case .transfer: return .transfer
        case .studio: return .recipes
        case .settings: return .settings
        }
    }
}

struct KomaSplitRootView: View {
    @ObservedObject var model: AppModel
    @Binding var selectedTab: KomaTab

    @State private var selection: KomaSidebarDestination? = .camera
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var showingPairingSheet = false
    @State private var showingManualWifiSheet = false
    @State private var manualSSID = ""
    @State private var manualPassword = ""

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarContent
        } detail: {
            let active = selection ?? .camera
            NavigationStack {
                detailView(for: active)
                    .environmentObject(model)
            }
            .id(active)
            .environment(\.komaIsInSplitView, true)
        }
        .navigationSplitViewStyle(.balanced)
        .background {
            keyboardShortcutButtons
        }
        .onAppear {
            if selection?.correspondingTab != selectedTab {
                selection = KomaSidebarDestination.defaultDestination(for: selectedTab)
            }
        }
        .onChange(of: selectedTab) { _, newTab in
            if selection?.correspondingTab != newTab {
                selection = KomaSidebarDestination.defaultDestination(for: newTab)
            }
        }
        .onChange(of: selection) { _, newDestination in
            guard let newDestination else { return }
            if selectedTab != newDestination.correspondingTab {
                selectedTab = newDestination.correspondingTab
            }
        }
        .sheet(isPresented: $showingPairingSheet) {
            PairingView()
        }
        .sheet(isPresented: $showingManualWifiSheet) {
            manualWifiSheet
        }
    }

    // MARK: - Sidebar

    private var sidebarContent: some View {
        List(selection: $selection) {
            Section("Camera") {
                Label("Camera", systemImage: "camera")
                    .tag(KomaSidebarDestination.camera)
            }

            Section("Library") {
                Label("Transfer", systemImage: "square.and.arrow.down.on.square")
                    .badge(model.transfer.frames.count > 0 ? model.transfer.frames.count : 0)
                    .tag(KomaSidebarDestination.transfer)

                Label("Photo Journal", systemImage: "book.pages")
                    .tag(KomaSidebarDestination.journal)
            }

            Section("Studio") {
                Label("C1–C7 Recipes", systemImage: "slider.horizontal.3")
                    .badge(model.studio.recipes.count > 0 ? model.studio.recipes.count : 0)
                    .tag(KomaSidebarDestination.recipes)

                Label("RAW Lab", systemImage: "wand.and.rays")
                    .tag(KomaSidebarDestination.rawLab)

                Label("Film Stats", systemImage: "chart.bar.xaxis")
                    .tag(KomaSidebarDestination.filmStats)

                Label("BLE Backup", systemImage: "externaldrive.badge.timemachine")
                    .tag(KomaSidebarDestination.backup)
            }

            Section("App") {
                Label("Settings", systemImage: "gearshape")
                    .tag(KomaSidebarDestination.settings)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Koma")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarHardwareFooter(
                model: model,
                onOpenPairing: { showingPairingSheet = true },
                onOpenManualWifi: { showingManualWifiSheet = true }
            )
        }
    }

    // MARK: - Detail Routing

    @ViewBuilder
    private func detailView(for destination: KomaSidebarDestination) -> some View {
        switch destination {
        case .camera:
            HomeView(selection: $selectedTab)
        case .transfer:
            TransferView(transfer: model.transfer, camera: model.camera)
        case .journal:
            PhotoJournal(transfer: model.transfer)
        case .recipes:
            RecipesWorkspaceView()
        case .rawLab:
            RawLabWorkspaceView()
        case .filmStats:
            FilmStatsWorkspaceView()
        case .backup:
            BackupWorkspaceView()
        case .settings:
            SettingsView()
        }
    }

    // MARK: - Hardware Keyboard Shortcuts

    private var keyboardShortcutButtons: some View {
        Group {
            Button("Camera") { selection = .camera }
                .keyboardShortcut("1", modifiers: .command)
            Button("Transfer") { selection = .transfer }
                .keyboardShortcut("2", modifiers: .command)
            Button("Photo Journal") { selection = .journal }
                .keyboardShortcut("3", modifiers: .command)
            Button("C1–C7 Recipes") { selection = .recipes }
                .keyboardShortcut("4", modifiers: .command)
            Button("RAW Lab") { selection = .rawLab }
                .keyboardShortcut("5", modifiers: .command)
            Button("Settings") { selection = .settings }
                .keyboardShortcut(",", modifiers: .command)
        }
        .labelsHidden()
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Manual Wi-Fi Sheet

    private var manualWifiSheet: some View {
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
}

// MARK: - Sidebar Live Hardware Status Footer

private struct SidebarHardwareFooter: View {
    @ObservedObject var model: AppModel
    let onOpenPairing: () -> Void
    let onOpenManualWifi: () -> Void

    private var paired: PairedCamera? { model.camera.pairedCamera }
    private var bleState: CameraConnectionState { model.camera.state }
    private var transfer: PhotoTransferService { model.transfer }

    private var cameraTitle: String {
        if let reported = model.camera.reportedModel, !reported.isEmpty {
            return CameraAssetCatalog.modelTitle(forCameraNamed: reported)
        }
        if let paired {
            return CameraAssetCatalog.modelTitle(for: paired)
        }
        return String(localized: "No Camera Paired")
    }

    private var ledColor: Color {
        if transfer.isImporting || transfer.wifiPhase.isBusy { return .komaWaiting }
        if transfer.wifiPhase.isConnected || bleState == .ready || model.studio.isUSBConnected { return .komaActive }
        switch bleState {
        case .bluetoothOff, .unauthorized: return .komaAlert
        case .searching, .connecting, .handshaking, .disconnected: return .komaWaiting
        default: return .secondary.opacity(0.45)
        }
    }

    private var statusSubtitle: String {
        switch transfer.wifiPhase {
        case .connectingUSB: return String(localized: "Waiting for USB-C…")
        case .wakingBLE: return String(localized: "Waking camera Wi-Fi…")
        case .joiningWifi(let ssid): return String(localized: "Joining \(ssid)…")
        case .connectingPTP: return String(localized: "Opening gallery…")
        case .connected(_, let count): return String(localized: "Wi-Fi · \(count) items")
        case .failed: return String(localized: "Wi-Fi retry needed")
        case .idle:
            if model.studio.isUSBConnected {
                return String(localized: "USB-C Studio Linked")
            }
            guard paired != nil else { return String(localized: "Tap Pair to connect") }
            switch bleState {
            case .ready:
                if let place = model.location.placeName, !place.isEmpty {
                    return place
                }
                return model.camera.geotagAvailable || model.isDemoMode
                    ? model.gpsQuality().label
                    : String(localized: "BLE Connected")
            case .searching, .connecting: return String(localized: "Searching…")
            case .handshaking: return String(localized: "Connecting…")
            case .disconnected: return String(localized: "Camera Away")
            case .paused: return String(localized: "Paused")
            case .bluetoothOff: return String(localized: "Bluetooth Off")
            case .unauthorized: return String(localized: "Bluetooth Blocked")
            case .noCamera: return String(localized: "Tap Pair to connect")
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color.komaHairline)
                .frame(height: 1)

            Group {
                if transfer.isImporting {
                    CameraImportProgress(transfer: transfer, embedded: true)
                        .padding(12)
                } else {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(ledColor.opacity(0.2))
                                .frame(width: 22, height: 22)
                            Circle()
                                .fill(ledColor)
                                .frame(width: 8, height: 8)
                        }
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(cameraTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            TimelineView(.periodic(from: .now, by: 5)) { _ in
                                Text(statusSubtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        quickActionButton
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
            }
            .background(Color.komaSurface.opacity(0.65))
        }
    }

    @ViewBuilder
    private var quickActionButton: some View {
        if transfer.wifiPhase.isBusy {
            Button {
                transfer.disconnectCamera()
            } label: {
                Text("Stop")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.komaAlert)
                    .padding(.horizontal, 11)
                    .frame(minWidth: 44, minHeight: 32)
                    .background(Color.komaAlert.opacity(0.12), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
        } else if transfer.wifiPhase.isConnected {
            Button {
                transfer.disconnectCamera()
            } label: {
                Text("End")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.komaAlert)
                    .padding(.horizontal, 11)
                    .frame(minWidth: 44, minHeight: 32)
                    .background(Color.komaAlert.opacity(0.12), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
        } else if paired == nil {
            Button(action: onOpenPairing) {
                Text("Pair")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.komaPrimaryButtonFg)
                    .padding(.horizontal, 12)
                    .frame(minWidth: 44, minHeight: 32)
                    .background(Color.komaPrimaryButtonBg, in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
        } else if model.camera.canWakeWifi {
            Button {
                transfer.selectedRoute = .wifi
                model.startWifiTransfer(skipBLEWake: false)
            } label: {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel("Pull Photos")
        } else {
            HStack(spacing: 2) {
                Button {
                    model.toggleBackgroundActive()
                } label: {
                    Image(systemName: model.isBackgroundActive ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(model.isBackgroundActive ? Color.secondary : Color.komaActive)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel(model.isBackgroundActive ? String(localized: "Pause") : String(localized: "Resume"))

                if bleState == .disconnected {
                    Button(action: onOpenManualWifi) {
                        Image(systemName: "wifi")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Manual Wi-Fi")
                }
            }
        }
    }
}
