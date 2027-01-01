//
//  MacActions.swift
//  KomaMac
//
//  Single action catalog, enablement rules, routing, and shared presentation
//  state for the macOS menu bar and workspace toolbars.
//

import Foundation
import FujiKit
import SwiftUI

// MARK: - Presentation State

enum MacImportPopoverAnchor: Equatable {
    case toolbar
    case emptyState
}

enum MacPresentationRequest: Equatable {
    case importFolder
    case exportSelection
    case newRecipe
    case importRecipeJSON
    case loadRAF
    case scanFolder
}

// MARK: - Action Catalog

enum MacAppAction: String, CaseIterable, Identifiable, Hashable {
    case importMenu
    case importUSBCamera
    case importFolder
    case importPhotos
    case exportSelected
    case revealLibrary
    case reloadLibrary

    case importRecipeJSON
    case newRecipe
    case undoLiveLook

    case loadRAF
    case saveRendered
    case revealRendered
    case shareRendered

    case scanFolder
    case reloadFilmStats
    case backToLibrary

    case toggleInspector

    var id: String { rawValue }
}

struct MacActionShortcut {
    let key: KeyEquivalent
    let modifiers: EventModifiers
    let label: String
}

struct MacActionDescriptor: Identifiable {
    let id: MacAppAction
    let title: String
    let systemImage: String
    let detail: String?
    let shortcut: MacActionShortcut?

    /// Every help string uses the same format: description, followed by the
    /// keyboard shortcut in parentheses when one exists.
    var help: String {
        let base = detail ?? title
        guard let shortcut else { return base }
        return "\(base) (\(shortcut.label))"
    }
}

enum MacActionCatalog {
    static func descriptor(for action: MacAppAction) -> MacActionDescriptor {
        switch action {
        case .importMenu:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Import"),
                systemImage: "square.and.arrow.down",
                detail: String(localized: "Import from USB-C Camera, SD Card / Folder, or Photos Library"),
                shortcut: nil
            )
        case .importUSBCamera:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Import from USB-C Camera…"),
                systemImage: "cable.connector",
                detail: String(localized: "Connect a camera in USB CARD READER mode"),
                shortcut: MacActionShortcut(key: "i", modifiers: [.command, .shift], label: "⇧⌘I")
            )
        case .importFolder:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Import Folder or SD Card…"),
                systemImage: "sdcard",
                detail: String(localized: "Choose a folder or SD card to scan"),
                shortcut: MacActionShortcut(key: "o", modifiers: [.command, .shift], label: "⇧⌘O")
            )
        case .importPhotos:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Import from Photos Library…"),
                systemImage: "photo.on.rectangle",
                detail: String(localized: "Scan Fujifilm photos in Apple Photos"),
                shortcut: MacActionShortcut(key: "p", modifiers: [.command, .shift], label: "⇧⌘P")
            )
        case .exportSelected:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Export Selected…"),
                systemImage: "square.and.arrow.up",
                detail: String(localized: "Copy selected photographs to a folder"),
                shortcut: MacActionShortcut(key: "e", modifiers: [.command, .shift], label: "⇧⌘E")
            )
        case .revealLibrary:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Reveal Library in Finder"),
                systemImage: "folder",
                detail: String(localized: "Show the Koma Library folder in Finder"),
                shortcut: MacActionShortcut(key: "r", modifiers: [.command, .shift], label: "⇧⌘R")
            )
        case .reloadLibrary:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Reload Library"),
                systemImage: "arrow.clockwise",
                detail: String(localized: "Reload the Koma Library from disk"),
                shortcut: MacActionShortcut(key: "r", modifiers: .command, label: "⌘R")
            )
        case .importRecipeJSON:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Import Recipes…"),
                systemImage: "square.and.arrow.down",
                detail: String(localized: "Import recipes from a JSON file"),
                shortcut: nil
            )
        case .newRecipe:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "New Recipe…"),
                systemImage: "plus",
                detail: String(localized: "Create a new film recipe"),
                shortcut: MacActionShortcut(key: "n", modifiers: .command, label: "⌘N")
            )
        case .undoLiveLook:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Undo Live Look (C0)"),
                systemImage: "arrow.uturn.backward",
                detail: String(localized: "Restore the previous live C0 camera settings"),
                shortcut: nil
            )
        case .loadRAF:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Load .RAF…"),
                systemImage: "doc.badge.plus",
                detail: String(localized: "Choose a .RAF file from Finder"),
                shortcut: nil
            )
        case .saveRendered:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Save to Library"),
                systemImage: "square.and.arrow.down.on.square",
                detail: String(localized: "Save the rendered image into the Koma Library"),
                shortcut: nil
            )
        case .revealRendered:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Reveal in Finder"),
                systemImage: "folder",
                detail: String(localized: "Show the rendered image in Finder"),
                shortcut: nil
            )
        case .shareRendered:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Share…"),
                systemImage: "square.and.arrow.up",
                detail: String(localized: "Share the rendered image"),
                shortcut: nil
            )
        case .scanFolder:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Scan Folder…"),
                systemImage: "folder.badge.gearshape",
                detail: String(localized: "Choose a folder to scan for Fujifilm metadata"),
                shortcut: nil
            )
        case .reloadFilmStats:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Reload Film Stats"),
                systemImage: "arrow.clockwise",
                detail: String(localized: "Scan the Koma Library or selected folder again"),
                shortcut: nil
            )
        case .backToLibrary:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Back to Library"),
                systemImage: "photo.stack",
                detail: String(localized: "Return to scanning the Koma Library"),
                shortcut: nil
            )
        case .toggleInspector:
            return MacActionDescriptor(
                id: action,
                title: String(localized: "Inspector"),
                systemImage: "sidebar.trailing",
                detail: String(localized: "Toggle Inspector"),
                shortcut: MacActionShortcut(key: "i", modifiers: [.command, .option], label: "⌥⌘I")
            )
        }
    }
}

// MARK: - Workspace Toolbar Specification

extension MacSidebarItem {
    var supportsInspector: Bool {
        switch self {
        case .transfer, .recipes: true
        case .rawLab, .filmStats: false
        }
    }

    /// Non-contextual actions stay visible in the toolbar, in this order.
    var toolbarActions: [MacAppAction] {
        switch self {
        case .transfer: [.importMenu, .revealLibrary, .reloadLibrary]
        case .recipes: [.importRecipeJSON, .newRecipe]
        case .rawLab: [.loadRAF]
        case .filmStats: [.scanFolder, .reloadFilmStats]
        }
    }

    /// Contextual actions live in the stable overflow menu so the toolbar
    /// never jumps when selection or render output changes.
    var overflowActions: [MacAppAction] {
        switch self {
        case .transfer: [.exportSelected]
        case .recipes: [.undoLiveLook]
        case .rawLab: [.saveRendered, .revealRendered, .shareRendered]
        case .filmStats: [.backToLibrary]
        }
    }
}

// MARK: - Action Router

@MainActor
struct MacActionRouter {
    let transfer: PhotoTransferService
    let studio: CameraStudioService
    let commands: MacAppCommandsState

    var activeRawOutput: RenderedRawOutput? {
        if let id = commands.selectedRawOutputID,
           let found = studio.renderedOutputs.first(where: { $0.id == id }) {
            return found
        }
        return studio.renderedOutputs.first
    }

    func descriptor(_ action: MacAppAction) -> MacActionDescriptor {
        MacActionCatalog.descriptor(for: action)
    }

    // MARK: Enablement

    func isEnabled(_ action: MacAppAction) -> Bool {
        switch action {
        case .importMenu:
            return !transfer.isImporting
        case .importUSBCamera:
            return !transfer.isImporting && !transfer.wifiPhase.isBusy
        case .importFolder, .importPhotos:
            return !transfer.isImporting
        case .exportSelected:
            return commands.selectedItem == .transfer
                && !transfer.selectedLocalFrames.isEmpty
                && !transfer.isSavingLocal
        case .revealLibrary:
            return true
        case .reloadLibrary:
            return !transfer.isLoadingLibrary
        case .importRecipeJSON, .newRecipe:
            return true
        case .undoLiveLook:
            return studio.isUSBConnected && studio.lastLiveSnapshot != nil && !studio.isUSBBusy
        case .loadRAF:
            return !studio.isRenderingRaw
        case .saveRendered, .revealRendered, .shareRendered:
            return activeRawOutput != nil
        case .scanFolder, .reloadFilmStats:
            return !studio.isScanningLooks
        case .backToLibrary:
            return commands.filmStatsFolder != nil && !studio.isScanningLooks
        case .toggleInspector:
            return commands.selectedItem.supportsInspector
        }
    }

    // MARK: Routing

    func perform(_ action: MacAppAction) {
        guard isEnabled(action) else { return }

        switch action {
        case .importMenu:
            break
        case .importUSBCamera:
            commands.selectedItem = .transfer
            requestCardReaderConnect()
        case .importFolder:
            commands.selectedItem = .transfer
            commands.presentation = .importFolder
        case .importPhotos:
            commands.selectedItem = .transfer
            transfer.selectedRoute = .photos
            transfer.importFromPhotosLibrary()
        case .exportSelected:
            commands.selectedItem = .transfer
            commands.exportTargets = transfer.selectedLocalFrames
            commands.presentation = .exportSelection
        case .revealLibrary:
            MacLibraryActions.revealRoot()
        case .reloadLibrary:
            transfer.reloadLibrary()
            KomaNoticeCenter.shared.showInfo(String(localized: "Library reloaded"))
        case .importRecipeJSON:
            commands.selectedItem = .recipes
            commands.presentation = .importRecipeJSON
        case .newRecipe:
            commands.selectedItem = .recipes
            commands.presentation = .newRecipe
        case .undoLiveLook:
            studio.undoLiveLook()
        case .loadRAF:
            commands.selectedItem = .rawLab
            commands.presentation = .loadRAF
        case .saveRendered:
            if let output = activeRawOutput {
                saveRenderedToLibrary(output)
            }
        case .revealRendered:
            if let output = activeRawOutput {
                MacLibraryActions.reveal([output.fileURL])
            }
        case .shareRendered:
            break // ShareLink owns the presentation.
        case .scanFolder:
            commands.selectedItem = .filmStats
            commands.presentation = .scanFolder
        case .reloadFilmStats:
            if let folder = commands.filmStatsFolder {
                studio.analyzeFolder(folder, securityScoped: true)
            } else {
                studio.analyzeKomaLibrary()
            }
        case .backToLibrary:
            commands.filmStatsFolder = nil
            studio.analyzeKomaLibrary()
        case .toggleInspector:
            commands.toggleInspector()
        }
    }

    // MARK: USB Mode Transitions

    func requestCardReaderConnect() {
        guard !transfer.isImporting,
              !transfer.wifiPhase.isBusy,
              !(studio.isConnectingUSB || studio.isConnectingRawConv) else { return }

        if transfer.wifiPhase.isConnected {
            commands.selectedItem = .transfer
            return
        }
        if isStudioConnected {
            commands.pendingModeSwitch = .cardReader
            return
        }
        commands.selectedItem = .transfer
        transfer.selectedRoute = .usb
        transfer.connectUSB()
    }

    func requestStudioConnect(primaryRawLab: Bool = false) {
        guard !transfer.isImporting,
              !transfer.wifiPhase.isBusy,
              !studio.isConnectingUSB,
              !studio.isConnectingRawConv,
              !studio.isUSBBusy else { return }

        if primaryRawLab, studio.rawConvCameraInfo != nil {
            commands.selectedItem = .rawLab
            return
        }
        if !primaryRawLab, studio.isUSBConnected {
            if commands.selectedItem == .transfer || commands.selectedItem == .filmStats {
                commands.selectedItem = .recipes
            }
            return
        }
        if isCardReaderConnected {
            commands.pendingModeSwitch = .rawConv
            return
        }
        if primaryRawLab {
            studio.connectRawConverter()
        } else {
            studio.connectUSBRecipes()
        }
    }

    private var isCardReaderConnected: Bool {
        transfer.wifiPhase.isConnected
    }

    private var isStudioConnected: Bool {
        studio.isUSBConnected || studio.rawConvCameraInfo != nil
    }

    // MARK: Cross-Workspace Navigation

    func openInRawLab(_ url: URL) {
        commands.selectedItem = .rawLab
        studio.selectRAF(url: url, securityScoped: false)
    }

    // MARK: Unified Workspace Status

    func subtitle(for workspace: MacSidebarItem) -> String {
        switch workspace {
        case .transfer:
            if transfer.isImporting {
                return transfer.statusMessage ?? String(localized: "Importing into Koma Library…")
            }
            if case .connected(let name, _) = transfer.wifiPhase {
                let camera = PhotoFormatting.displayCameraName(name) ?? name
                return String(localized: "\(camera) · \(transfer.frames.count) frames")
            }
            if transfer.frames.count == 1 {
                return String(localized: "1 frame in Koma Library")
            }
            return String(localized: "\(transfer.frames.count) frames in Koma Library")

        case .recipes:
            if let activity = studio.activeUSBActivity {
                return activity.shortLabel
            }
            if let badge = studio.sharedUSBBadgeLabel {
                return badge
            }
            return String(localized: "\(studio.recipes.count) recipes")

        case .rawLab:
            if let activity = studio.activeUSBActivity {
                return activity.shortLabel
            }
            if let info = studio.rawConvCameraInfo {
                let model = PhotoFormatting.displayCameraName(info.model) ?? info.model
                return String(localized: "Shared USB · \(model)")
            }
            if studio.isConnectingRawConv {
                return String(localized: "Connecting USB RAW CONV.…")
            }
            return String(localized: "Offline .RAF Preview · USB-C X-Processor")

        case .filmStats:
            if studio.isScanningLooks {
                return String(localized: "Scanning Fujifilm metadata…")
            }
            if let folder = commands.filmStatsFolder {
                return folder.lastPathComponent
            }
            if let counts = studio.lookCounts, counts.frames > 0 {
                return String(localized: "Koma Library · \(counts.frames) frames")
            }
            return String(localized: "Koma Library")
        }
    }

    // MARK: Import Popover

    func toggleImportPopover(at anchor: MacImportPopoverAnchor) {
        commands.importPopoverAnchor = (commands.importPopoverAnchor == anchor) ? nil : anchor
    }

    func importPopoverBinding(for anchor: MacImportPopoverAnchor) -> Binding<Bool> {
        Binding(
            get: { self.commands.importPopoverAnchor == anchor },
            set: { isPresented in
                if !isPresented, self.commands.importPopoverAnchor == anchor {
                    self.commands.importPopoverAnchor = nil
                }
            }
        )
    }

    // MARK: Helpers

    private func saveRenderedToLibrary(_ output: RenderedRawOutput) {
        let source = output.fileURL
        let root = PhotoTransferService.libraryRoot
        let dayFormatter = DateFormatter()
        dayFormatter.calendar = Calendar(identifier: .gregorian)
        dayFormatter.locale = Locale(identifier: "en_US_POSIX")
        dayFormatter.dateFormat = "yyyy-MM-dd"
        let dayName = dayFormatter.string(from: Date())
        let dayFolder = root.appendingPathComponent(dayName, isDirectory: true)
        let transfer = self.transfer

        Task.detached(priority: .userInitiated) {
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: dayFolder, withIntermediateDirectories: true)
                let stem = source.deletingPathExtension().lastPathComponent
                let ext = source.pathExtension
                var dest = dayFolder.appendingPathComponent(source.lastPathComponent)
                var suffix = 2
                while fm.fileExists(atPath: dest.path) {
                    let name = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
                    dest = dayFolder.appendingPathComponent(name)
                    suffix += 1
                }
                try fm.copyItem(at: source, to: dest)
                let fileName = dest.lastPathComponent
                await MainActor.run {
                    transfer.reloadLibrary()
                    KomaNoticeCenter.shared.showSuccess(String(localized: "Saved \(fileName) to Library"))
                }
            } catch {
                await MainActor.run {
                    KomaNoticeCenter.shared.showError(error.localizedDescription)
                }
            }
        }
    }
}

// MARK: - Shared UI State Helpers

extension MacAppCommandsState {
    func presentationBinding(_ request: MacPresentationRequest) -> Binding<Bool> {
        Binding(
            get: { self.presentation == request },
            set: { isPresented in
                if !isPresented, self.presentation == request {
                    self.presentation = nil
                }
            }
        )
    }
}

extension View {
    /// Applies a catalog shortcut when present, leaving the command untouched
    /// for actions that have no keyboard shortcut.
    @ViewBuilder
    func komaKeyboardShortcut(_ shortcut: MacActionShortcut?) -> some View {
        if let shortcut {
            keyboardShortcut(shortcut.key, modifiers: shortcut.modifiers)
        } else {
            self
        }
    }
}
