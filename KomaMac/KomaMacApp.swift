//
//  KomaMacApp.swift
//  KomaMac
//
//  Native macOS companion for Fujifilm USB-C transfer, SD card import,
//  custom film recipes, in-camera X-Processor RAW conversion, and film stats.
//

import AppKit
import Combine
import Observation
import SwiftUI

enum MacSidebarItem: String, CaseIterable, Identifiable, Hashable {
    case transfer
    case recipes
    case rawLab
    case filmStats

    var id: String { rawValue }

    var title: String {
        switch self {
        case .transfer: String(localized: "Library")
        case .recipes: String(localized: "Recipes")
        case .rawLab: String(localized: "RAW Lab")
        case .filmStats: String(localized: "Film Stats")
        }
    }

    var systemImage: String {
        switch self {
        case .transfer: "photo.on.rectangle.angled"
        case .recipes: "slider.horizontal.3"
        case .rawLab: "camera.aperture"
        case .filmStats: "chart.bar.xaxis"
        }
    }
}

enum MacUSBModeSwitchTarget: Identifiable {
    case cardReader
    case rawConv

    var id: String {
        switch self {
        case .cardReader: return "cardReader"
        case .rawConv: return "rawConv"
        }
    }
}

@MainActor
@Observable
final class MacAppCommandsState {
    var selectedItem: MacSidebarItem = .transfer
    var isInspectorPresented = true
    var isRecipeInspectorPresented = true

    var pendingConnectUSB = false
    var pendingImportFolder = false
    var pendingImportPhotos = false
    var pendingNewRecipe = false
    var pendingRawLabURL: URL? = nil
    var pendingModeSwitch: MacUSBModeSwitchTarget? = nil

    @ObservationIgnored
    let exportSelectedSignal = PassthroughSubject<Void, Never>()

    var supportsInspector: Bool {
        selectedItem == .transfer || selectedItem == .recipes
    }

    var activeInspectorPresented: Bool {
        get {
            switch selectedItem {
            case .transfer: return isInspectorPresented
            case .recipes: return isRecipeInspectorPresented
            default: return false
            }
        }
        set {
            switch selectedItem {
            case .transfer: isInspectorPresented = newValue
            case .recipes: isRecipeInspectorPresented = newValue
            default: break
            }
        }
    }
}

@main
struct KomaMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @StateObject private var transfer = PhotoTransferService()
    @StateObject private var studio = CameraStudioService()
    @State private var commands = MacAppCommandsState()

    var body: some Scene {
        Window("Koma", id: "main") {
            MacRootView(transfer: transfer, studio: studio, commands: commands)
                .frame(minWidth: 960, minHeight: 620)
                .containerBackground(Color.komaMacCanvas, for: .window)
                .onAppear {
                    let studioService = studio
                    let transferService = transfer
                    transferService.onWillConnectUSB = { [weak studioService] in
                        await studioService?.closeAllSessions()
                    }
                    studioService.onWillConnectUSB = { [weak transferService] in
                        await transferService?.disconnectUSBIfNeeded()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    studio.handleAppDidBecomeActive()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    transfer.cancelActiveOperation()
                    transfer.disconnectCamera()
                    studio.shutdownForTermination()
                }
        }
        .defaultSize(width: 1200, height: 780)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Recipe…") {
                    commands.selectedItem = .recipes
                    commands.pendingNewRecipe = true
                }
                .keyboardShortcut("n", modifiers: .command)

                Divider()

                Button("Import from USB-C Camera…") {
                    commands.selectedItem = .transfer
                    commands.pendingConnectUSB = true
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])

                Button("Import Folder or SD Card…") {
                    commands.selectedItem = .transfer
                    commands.pendingImportFolder = true
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("Import from Photos Library…") {
                    commands.selectedItem = .transfer
                    commands.pendingImportPhotos = true
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(transfer.isImporting)

                Button("Reload Library") {
                    transfer.reloadLibrary()
                    KomaNoticeCenter.shared.showInfo(String(localized: "Library reloaded"))
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(transfer.isLoadingLibrary)

                Divider()

                Button("Export Selected…") {
                    commands.exportSelectedSignal.send()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(commands.selectedItem != .transfer || transfer.selectedLocalFrames.isEmpty)

                Button("Reveal Library in Finder") {
                    MacLibraryActions.revealRoot()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }

            CommandGroup(after: .sidebar) {
                Button("Library") {
                    commands.selectedItem = .transfer
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("Recipes") {
                    commands.selectedItem = .recipes
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("RAW Lab") {
                    commands.selectedItem = .rawLab
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("Film Stats") {
                    commands.selectedItem = .filmStats
                }
                .keyboardShortcut("4", modifiers: .command)

                Divider()

                Button(commands.activeInspectorPresented ? "Hide Inspector" : "Show Inspector") {
                    commands.activeInspectorPresented.toggle()
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(!commands.supportsInspector)
            }
        }

        Settings {
            MacSettingsView(transfer: transfer, studio: studio)
                .containerBackground(Color.komaMacCanvas, for: .window)
        }
    }
}

final class MacAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MacAppIcon.applySaved()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            NSApplication.shared.registerForRemoteNotifications()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
