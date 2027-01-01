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

    /// Inspector visibility is stored per workspace instead of as one flag
    /// per view. Workspaces opt in through `MacSidebarItem.supportsInspector`.
    var inspectorVisibility: [MacSidebarItem: Bool] = [.transfer: true, .recipes: true]

    /// One shared presentation request used by toolbar actions and menu
    /// commands alike. Workspace views bind their own sheets/file pickers to it.
    var presentation: MacPresentationRequest?
    var exportTargets: [LocalFrame] = []
    var selectedRawOutputID: UUID?
    var filmStatsFolder: URL?
    var importPopoverAnchor: MacImportPopoverAnchor?

    var pendingModeSwitch: MacUSBModeSwitchTarget? = nil

    var supportsInspector: Bool { selectedItem.supportsInspector }

    var activeInspectorPresented: Bool {
        get { isInspectorPresented(for: selectedItem) }
        set { setInspector(newValue, for: selectedItem) }
    }

    func isInspectorPresented(for workspace: MacSidebarItem) -> Bool {
        inspectorVisibility[workspace] ?? false
    }

    func setInspector(_ presented: Bool, for workspace: MacSidebarItem) {
        guard workspace.supportsInspector else { return }
        inspectorVisibility[workspace] = presented
    }

    func toggleInspector() {
        setInspector(!isInspectorPresented(for: selectedItem), for: selectedItem)
    }
}

@main
struct KomaMacApp: App {
    @NSApplicationDelegateAdaptor(MacAppDelegate.self) private var appDelegate
    @StateObject private var transfer = PhotoTransferService()
    @StateObject private var studio = CameraStudioService()
    @State private var commands = MacAppCommandsState()

    private var router: MacActionRouter {
        MacActionRouter(transfer: transfer, studio: studio, commands: commands)
    }

    var body: some Scene {
        Window("Koma", id: "main") {
            MacRootView(transfer: transfer, studio: studio, commands: commands, router: router)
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
                let newRecipe = router.descriptor(.newRecipe)
                Button(newRecipe.title) {
                    router.perform(.newRecipe)
                }
                .komaKeyboardShortcut(newRecipe.shortcut)

                Divider()

                let importUSB = router.descriptor(.importUSBCamera)
                Button(importUSB.title) {
                    router.perform(.importUSBCamera)
                }
                .komaKeyboardShortcut(importUSB.shortcut)
                .disabled(!router.isEnabled(.importUSBCamera))

                let importFolder = router.descriptor(.importFolder)
                Button(importFolder.title) {
                    router.perform(.importFolder)
                }
                .komaKeyboardShortcut(importFolder.shortcut)
                .disabled(!router.isEnabled(.importFolder))

                let importPhotos = router.descriptor(.importPhotos)
                Button(importPhotos.title) {
                    router.perform(.importPhotos)
                }
                .komaKeyboardShortcut(importPhotos.shortcut)
                .disabled(!router.isEnabled(.importPhotos))

                let reloadLibrary = router.descriptor(.reloadLibrary)
                Button(reloadLibrary.title) {
                    router.perform(.reloadLibrary)
                }
                .komaKeyboardShortcut(reloadLibrary.shortcut)
                .disabled(!router.isEnabled(.reloadLibrary))

                Divider()

                let exportSelected = router.descriptor(.exportSelected)
                Button(exportSelected.title) {
                    router.perform(.exportSelected)
                }
                .komaKeyboardShortcut(exportSelected.shortcut)
                .disabled(!router.isEnabled(.exportSelected))

                let revealLibrary = router.descriptor(.revealLibrary)
                Button(revealLibrary.title) {
                    router.perform(.revealLibrary)
                }
                .komaKeyboardShortcut(revealLibrary.shortcut)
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

                let inspector = router.descriptor(.toggleInspector)
                Button(commands.activeInspectorPresented ? String(localized: "Hide Inspector") : String(localized: "Show Inspector")) {
                    router.perform(.toggleInspector)
                }
                .komaKeyboardShortcut(inspector.shortcut)
                .disabled(!router.isEnabled(.toggleInspector))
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
