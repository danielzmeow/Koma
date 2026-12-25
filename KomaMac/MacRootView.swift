//
//  MacRootView.swift
//  KomaMac
//
//  Native macOS NavigationSplitView shell uniting Library, Recipes, RAW Lab,
//  and Film Stats with a dot-free dual USB mode switcher (Card Reader vs
//  RAW Conv.), unified Import popover, and native desktop keyboard workflows.
//

import AppKit
import FujiKit
import SwiftUI
import UniformTypeIdentifiers

struct MacRootView: View {
    @ObservedObject var transfer: PhotoTransferService
    @ObservedObject var studio: CameraStudioService
    @Bindable var commands: MacAppCommandsState

    private var isCardReaderConnected: Bool { transfer.wifiPhase.isConnected }
    private var isCardReaderBusy: Bool { transfer.wifiPhase.isBusy }
    private var isStudioConnected: Bool { studio.isUSBConnected || studio.rawConvCameraInfo != nil }
    private var isStudioBusy: Bool { studio.isConnectingUSB || studio.isConnectingRawConv }

    private var activeCameraTitle: String {
        if case .connected(let name, _) = transfer.wifiPhase {
            return PhotoFormatting.displayCameraName(name) ?? name
        }
        if let label = studio.usbCameraDisplayLabel {
            return PhotoFormatting.displayCameraName(label) ?? label
        }
        if let info = studio.rawConvCameraInfo {
            let model = PhotoFormatting.displayCameraName(info.model) ?? info.model
            return info.firmware.isEmpty ? model : "\(model) · fw \(info.firmware)"
        }
        return String(localized: "Camera")
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            ZStack {
                switch commands.selectedItem {
                case .transfer:
                    MacLibraryView(
                        transfer: transfer,
                        studio: studio,
                        commands: commands,
                        onRequestCardReader: requestCardReaderConnect
                    )
                case .recipes:
                    MacRecipesView(
                        studio: studio,
                        commands: commands,
                        onRequestStudioConnect: requestStudioConnect
                    )
                case .rawLab:
                    MacRawLabView(
                        studio: studio,
                        transfer: transfer,
                        commands: commands,
                        onRequestStudioConnect: requestStudioConnect
                    )
                case .filmStats:
                    MacFilmStatsView(studio: studio, transfer: transfer)
                }
            }
            .id(commands.selectedItem)
            .transition(.opacity)
            .animation(KomaMacMotion.tabSwitch, value: commands.selectedItem)
        }
        .navigationSplitViewStyle(.balanced)
        .background(Color.komaMacCanvas)
        .alert(
            item: $commands.pendingModeSwitch
        ) { target in
            switch target {
            case .cardReader:
                Alert(
                    title: Text("Switch to USB CARD READER?"),
                    message: Text("Your \(activeCameraTitle) is currently connected in USB RAW CONV. mode for Studio. Switch the camera's USB mode to USB CARD READER, then continue."),
                    primaryButton: .default(Text("Disconnect & Connect")) {
                        commands.selectedItem = .transfer
                        transfer.selectedRoute = .usb
                        transfer.connectUSB()
                    },
                    secondaryButton: .cancel()
                )
            case .rawConv:
                Alert(
                    title: Text("Switch to USB RAW CONV.?"),
                    message: Text("Your \(activeCameraTitle) is currently connected in USB CARD READER mode. Switch the camera's USB mode to USB RAW CONV., then continue."),
                    primaryButton: .default(Text("Disconnect & Connect")) {
                        studio.connectUSBRecipes()
                    },
                    secondaryButton: .cancel()
                )
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: Binding<MacSidebarItem?>(
            get: { commands.selectedItem },
            set: { if let item = $0 { commands.selectedItem = item } }
        )) {
            Section("Library") {
                sidebarRow(.transfer, badge: transfer.frames.count)
            }

            Section("Studio") {
                sidebarRow(.recipes, badge: studio.recipes.count)
                sidebarRow(.rawLab)
                sidebarRow(.filmStats)
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 208, ideal: 228, max: 264)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            sidebarFooter
        }
    }

    @ViewBuilder
    private func sidebarRow(_ item: MacSidebarItem, badge: Int = 0) -> some View {
        let isSelected = commands.selectedItem == item
        HStack(spacing: 9) {
            KomaMacIcon(kind: iconKind(for: item), isSelected: isSelected, size: 16)
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            Text(item.title)
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .badge(badge > 0 ? badge : 0)
        .tag(item)
    }

    private func iconKind(for item: MacSidebarItem) -> KomaMacIconKind {
        switch item {
        case .transfer: .photosLibrary
        case .recipes: .recipes
        case .rawLab: .rawLab
        case .filmStats: .filmStats
        }
    }

    // MARK: - Dot-Free Dual USB Mode Switcher

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().overlay(Color.komaHairline)
            if transfer.isImporting {
                CameraImportProgress(transfer: transfer, embedded: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            } else {
                usbModeSwitcher
                    .padding(10)
            }
        }
        .animation(KomaMacMotion.panel, value: transfer.isImporting)
        .animation(KomaMacMotion.panel, value: isCardReaderConnected)
        .animation(KomaMacMotion.panel, value: isCardReaderBusy)
        .animation(KomaMacMotion.panel, value: isStudioConnected)
        .animation(KomaMacMotion.panel, value: isStudioBusy)
    }

    private var usbModeSwitcher: some View {
        let isAnyConnected = isCardReaderConnected || isStudioConnected
        let isAnyBusy = isCardReaderBusy || isStudioBusy
        let headerTitle: String = {
            if isAnyBusy { return String(localized: "Connecting…") }
            if isAnyConnected { return activeCameraTitle }
            return String(localized: "No Camera")
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(headerTitle)
                    .font(KomaMacFont.slotTitle)
                    .foregroundStyle(isAnyConnected || isAnyBusy ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if isAnyBusy {
                    Button("Cancel", action: cancelActiveUSBConnection)
                        .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
                } else if isAnyConnected {
                    Button("Eject", action: disconnectActiveUSB)
                        .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
                        .disabled(transfer.isImporting || studio.isUSBBusy)
                } else {
                    Text("USB-C")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 28)
                        .background(Color.komaMacWell, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }
            .frame(minHeight: 28)
            .padding(.horizontal, 2)

            HStack(spacing: 6) {
                usbModeButton(
                    title: String(localized: "Card Reader"),
                    subtitle: isCardReaderBusy
                        ? String(localized: "Waiting…")
                        : (isCardReaderConnected
                           ? String(localized: "\(transfer.remoteFrames.count) frames")
                           : String(localized: "Import photos")),
                    isActive: isCardReaderConnected,
                    isWaiting: isCardReaderBusy,
                    isDisabled: isCardReaderBusy || isStudioBusy || transfer.isImporting || studio.isUSBBusy
                ) {
                    requestCardReaderConnect()
                }

                usbModeButton(
                    title: String(localized: "RAW Conv."),
                    subtitle: isStudioBusy
                        ? String(localized: "Waiting…")
                        : (isStudioConnected
                           ? String(localized: "Studio ready")
                           : String(localized: "Recipes / RAW")),
                    isActive: isStudioConnected,
                    isWaiting: isStudioBusy,
                    isDisabled: isCardReaderBusy || isStudioBusy || transfer.isImporting || studio.isUSBBusy
                ) {
                    requestStudioConnect()
                }
            }
        }
    }

    private func usbModeButton(
        title: String,
        subtitle: String,
        isActive: Bool,
        isWaiting: Bool,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isActive ? Color.komaPrimaryButtonFg : Color.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(KomaMacFont.mono(9))
                    .foregroundStyle(
                        isActive
                            ? Color.komaPrimaryButtonFg.opacity(0.75)
                            : (isWaiting ? Color.komaWaiting : Color.secondary)
                    )
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                isActive
                    ? Color.komaPrimaryButtonBg
                    : (isWaiting ? Color.komaWaiting.opacity(0.12) : Color.komaMacPaper),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isActive
                            ? Color.clear
                            : (isWaiting ? Color.komaWaiting : Color.komaHairline),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .opacity(isDisabled && !isActive && !isWaiting ? 0.5 : 1)
        .disabled(isDisabled)
    }

    // MARK: - Unified USB Mode Transitions

    private func requestCardReaderConnect() {
        guard !transfer.isImporting, !isCardReaderBusy, !isStudioBusy else { return }
        if isCardReaderConnected {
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

    private func requestStudioConnect() {
        guard !transfer.isImporting, !isCardReaderBusy, !isStudioBusy, !studio.isUSBBusy else { return }
        if isStudioConnected {
            if commands.selectedItem == .transfer || commands.selectedItem == .filmStats {
                commands.selectedItem = .recipes
            }
            return
        }
        if isCardReaderConnected {
            commands.pendingModeSwitch = .rawConv
            return
        }
        studio.connectUSBRecipes()
    }

    private func cancelActiveUSBConnection() {
        if transfer.wifiPhase.isBusy {
            transfer.cancelActiveOperation()
        }
        if studio.isConnectingUSB {
            studio.cancelUSBRecipeConnect()
        }
        if studio.isConnectingRawConv {
            studio.cancelRawConverterConnect()
        }
    }

    private func disconnectActiveUSB() {
        if isCardReaderConnected {
            transfer.disconnectCamera()
        }
        if isStudioConnected {
            Task { await studio.disconnectUSBRecipes() }
        }
    }
}

// MARK: - Library Workspace (with Unified Import Popover & Card Reader Drawer)

private struct MacLibraryView: View {
    @ObservedObject var transfer: PhotoTransferService
    @ObservedObject var studio: CameraStudioService
    @Bindable var commands: MacAppCommandsState
    let onRequestCardReader: () -> Void

    @State private var showingImportPopover = false
    @State private var showingFolderPicker = false
    @State private var showingExportPicker = false
    @State private var exportTargets: [LocalFrame] = []
    @State private var selectedFilmFilter: String? = nil
    @State private var inspectedFrameID: String? = nil
    @State private var selectionAnchorID: String? = nil
    @State private var lightboxFrame: LocalFrame? = nil
    @State private var photosToDelete: [ImportedPhoto] = []
    @State private var confirmingDeletion = false
    @State private var isDropTargeted = false
    @FocusState private var focusedFrameID: String?

    private struct DayFrameSection: Identifiable {
        let day: String
        let frames: [LocalFrame]
        var id: String { day }
    }

    private var phase: WifiConnectionPhase { transfer.wifiPhase }
    private var canStartImport: Bool { !transfer.isImporting && !phase.isBusy && !phase.isConnected }
    private var selectedFrames: [LocalFrame] { transfer.selectedLocalFrames }

    private var inspectedFrame: LocalFrame? {
        if let id = inspectedFrameID, let found = transfer.frames.first(where: { $0.id == id }) {
            return found
        }
        return selectedFrames.first
    }

    private var availableFilmFilters: [String] {
        Set(transfer.frames.compactMap(\.film)).sorted()
    }

    private var filteredFrames: [LocalFrame] {
        guard let filter = selectedFilmFilter else { return transfer.frames }
        return transfer.frames.filter { $0.film == filter }
    }

    private var hiddenSelectedCount: Int {
        guard selectedFilmFilter != nil else { return 0 }
        let visibleIDs = Set(filteredFrames.map(\.id))
        return transfer.selectedLocalIDs.subtracting(visibleIDs).count
    }

    private var groupedFilteredDays: [DayFrameSection] {
        var order: [String] = []
        var buckets: [String: [LocalFrame]] = [:]
        for frame in filteredFrames {
            let day = frame.primary.day
            if buckets[day] == nil { order.append(day) }
            buckets[day, default: []].append(frame)
        }
        return order.map { DayFrameSection(day: $0, frames: buckets[$0] ?? []) }
    }

    private var importFilterSummary: String {
        let raw = transfer.includeRAW ? String(localized: "RAW on") : String(localized: "RAW off")
        let mov = transfer.includeMovies ? String(localized: "Movies on") : String(localized: "Movies off")
        let limit = transfer.lastCountLimit.map { String(localized: "Last \($0)") } ?? String(localized: "All")
        return "\(raw) · \(mov) · \(limit)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if transfer.isImporting || transfer.resultText != nil {
                    importStatusCard
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if phase.isBusy {
                    connectingCard
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else if phase.isConnected {
                    cameraGallerySection
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                librarySection
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .animation(KomaMacMotion.panel, value: transfer.isImporting)
            .animation(KomaMacMotion.panel, value: transfer.resultText != nil)
            .animation(KomaMacMotion.panel, value: phase.isBusy)
            .animation(KomaMacMotion.panel, value: phase.isConnected)
            .animation(KomaMacMotion.filter, value: selectedFilmFilter)
            .animation(KomaMacMotion.filter, value: filteredFrames.map(\.id))
        }
        .scrollContentBackground(.hidden)
        .background(Color.komaMacCanvas)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .background(Color.accentColor.opacity(0.06))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            handleDroppedURLs(urls)
        } isTargeted: { targeted in
            withAnimation(.easeOut(duration: 0.14)) {
                isDropTargeted = targeted
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !selectedFrames.isEmpty {
                selectionStatusBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(KomaMacMotion.panel, value: selectedFrames.isEmpty)
        .navigationTitle("Library")
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar { toolbarContent }
        .inspector(isPresented: $commands.isInspectorPresented) {
            inspectorPane
                .inspectorColumnWidth(min: 300, ideal: 340, max: 420)
        }
        .fileImporter(
            isPresented: $showingFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                transfer.selectedRoute = .folder
                transfer.importFromFolder(url)
            case .failure(let error):
                transfer.lastError = error.localizedDescription
            }
        }
        .fileImporter(
            isPresented: $showingExportPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let folder = urls.first {
                    let targets = exportTargets.isEmpty ? selectedFrames : exportTargets
                    exportFrames(targets, to: folder)
                }
            case .failure(let error):
                transfer.lastError = error.localizedDescription
            }
            exportTargets = []
        }
        .sheet(item: $lightboxFrame) { frame in
            MacPhotoLightbox(frame: frame)
        }
        .alert("Delete from Koma?", isPresented: $confirmingDeletion) {
            Button("Cancel", role: .cancel) { photosToDelete = [] }
            Button("Delete", role: .destructive) {
                let photos = photosToDelete
                photosToDelete = []
                guard !photos.isEmpty else { return }
                transfer.isSavingLocal = true
                Task {
                    defer { transfer.isSavingLocal = false }
                    await transfer.deleteImportedPhotos(photos)
                    clearLocalSelection()
                }
            }
        } message: {
            Text("This removes the selected files from Koma's library.")
        }
        .alert(
            "Library",
            isPresented: Binding(
                get: { transfer.lastError != nil },
                set: { if !$0 { transfer.lastError = nil } }
            ),
            presenting: transfer.lastError
        ) { _ in
            Button("OK", role: .cancel) { transfer.lastError = nil }
        } message: { error in
            Text(error)
        }
        .onAppear {
            consumePendingTransferCommands()
        }
        .onChange(of: commands.pendingConnectUSB) { _, pending in
            if pending { consumePendingTransferCommands() }
        }
        .onChange(of: commands.pendingImportFolder) { _, pending in
            if pending { consumePendingTransferCommands() }
        }
        .onChange(of: commands.pendingImportPhotos) { _, pending in
            if pending { consumePendingTransferCommands() }
        }
        .onReceive(commands.exportSelectedSignal) { _ in
            guard !selectedFrames.isEmpty else { return }
            exportTargets = selectedFrames
            showingExportPicker = true
        }
        .onChange(of: transfer.frames.map(\.id)) { _, ids in
            let valid = Set(ids)
            transfer.selectedLocalIDs.formIntersection(valid)
            if let current = inspectedFrameID, !valid.contains(current) {
                inspectedFrameID = transfer.selectedLocalIDs.first
            }
            if let anchor = selectionAnchorID, !valid.contains(anchor) {
                selectionAnchorID = transfer.selectedLocalIDs.first
            }
        }
    }

    private func consumePendingTransferCommands() {
        if commands.pendingConnectUSB {
            commands.pendingConnectUSB = false
            onRequestCardReader()
        }
        if commands.pendingImportFolder {
            commands.pendingImportFolder = false
            if !transfer.isImporting {
                showingFolderPicker = true
            }
        }
        if commands.pendingImportPhotos {
            commands.pendingImportPhotos = false
            if !transfer.isImporting {
                transfer.selectedRoute = .photos
                transfer.importFromPhotosLibrary()
            }
        }
    }

    // MARK: - Inspector

    @ViewBuilder
    private var inspectorPane: some View {
        ZStack {
            if let frame = inspectedFrame {
                let rafURL: URL? = frame.raw?.url ?? (frame.primary.kind == .raw ? frame.primary.url : nil)
                PhotoInspectorContent(
                    frame: frame,
                    onQuickLook: { lightboxFrame = frame },
                    onOpenInRawLab: rafURL.map { url in
                        {
                            commands.pendingRawLabURL = url
                            commands.selectedItem = .rawLab
                        }
                    },
                    onRevealInFinder: { MacLibraryActions.reveal([frame.primary.url]) },
                    onDelete: { confirmDeletion(of: [frame]) }
                )
                .id(frame.id)
                .transition(.opacity)
            } else {
                ContentUnavailableView(
                    "No Selection",
                    systemImage: "photo",
                    description: Text("Select a photograph to inspect exposure and Fujifilm recipe details.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id("empty")
                .transition(.opacity)
            }
        }
        .background(Color.komaMacPaper.ignoresSafeArea())
        .animation(KomaMacMotion.tabSwitch, value: inspectedFrame?.id)
    }

    // MARK: - Clean Toolbar (Single Import ▾ Popover + Reload + Inspector)

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                showingImportPopover.toggle()
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .help("Import from USB-C Camera, SD Card / Folder, or Photos Library")
            .disabled(transfer.isImporting)
            .popover(isPresented: $showingImportPopover, arrowEdge: .bottom) {
                MacImportPopover(
                    transfer: transfer,
                    canConnectUSB: !phase.isBusy && !transfer.isImporting,
                    onConnectUSB: {
                        showingImportPopover = false
                        onRequestCardReader()
                    },
                    onImportFolder: {
                        showingImportPopover = false
                        showingFolderPicker = true
                    },
                    onImportPhotos: {
                        showingImportPopover = false
                        transfer.selectedRoute = .photos
                        transfer.importFromPhotosLibrary()
                    }
                )
            }

            Button {
                transfer.reloadLibrary()
            } label: {
                Label("Reload", systemImage: "arrow.clockwise")
            }
            .help("Reload Koma Library (⌘R)")
            .disabled(transfer.isLoadingLibrary)
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                commands.isInspectorPresented.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .help("Toggle Inspector (⌥⌘I)")
        }
    }

    // MARK: - Import Status & Camera Drawer

    private var importStatusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if transfer.isImporting {
                CameraImportProgress(transfer: transfer, embedded: true)
            }
            if let result = transfer.resultText, !transfer.isImporting {
                HStack(spacing: 10) {
                    Image(systemName: transfer.retryFailed != nil ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(transfer.retryFailed != nil ? Color.komaWaiting : Color.komaActive)
                    Text(result)
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer()
                    if let retry = transfer.retryFailed {
                        Button("Retry Failed", action: retry)
                            .buttonStyle(.bordered)
                    }
                }
            }
        }
        .komaCard(cornerRadius: 12, padding: 14, bordered: true)
    }

    private var connectingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .tint(Color.komaWaiting)
            VStack(alignment: .leading, spacing: 2) {
                Text("Connecting USB-C Card Reader")
                    .font(.headline)
                Text(transfer.statusMessage ?? String(localized: "Waiting for camera in USB CARD READER mode…"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button("Cancel") {
                transfer.cancelActiveOperation()
            }
            .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
        }
        .komaMacPaperCard(cornerRadius: 10, padding: 16)
    }

    private var selectedRemoteFrameCount: Int {
        transfer.remoteFrames.filter { frame in
            transfer.selectedItemIDs.contains(frame.primary.id)
                || (frame.raw.map { transfer.selectedItemIDs.contains($0.id) } ?? false)
        }.count
    }

    private var cameraGallerySection: some View {
        let cameraName: String = {
            if case .connected(let name, _) = phase {
                return PhotoFormatting.displayCameraName(name) ?? name
            }
            return String(localized: "Fujifilm USB")
        }()
        let frameCount = transfer.remoteFrames.count
        let fileCount = transfer.remoteItems.count
        let selectedFramesCount = selectedRemoteFrameCount
        let selectedFilesCount = transfer.selectedItemIDs.count
        let allSelected = !transfer.remoteItems.isEmpty && selectedFilesCount == fileCount

        let countSummary = frameCount == fileCount
            ? String(localized: "\(frameCount) frames on card")
            : String(localized: "\(frameCount) frames (\(fileCount) files) on card")

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                KomaMacIcon(kind: .usbCamera, isSelected: false, size: 16)
                    .foregroundStyle(.primary)
                Text(cameraName)
                    .font(KomaMacFont.sectionTitle)
                    .foregroundStyle(.primary)
                MacModeTag(text: "CARD READER", tone: .reader)
                Text(countSummary)
                    .font(KomaMacFont.mono(11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button(allSelected ? String(localized: "Clear Selection") : String(localized: "Select All")) {
                    if allSelected { transfer.clearSelection() } else { transfer.selectAllRemote() }
                }
                .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
                .disabled(transfer.isImporting || transfer.remoteItems.isEmpty)

                Button("Disconnect") {
                    transfer.disconnectCamera()
                }
                .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
                .disabled(transfer.isImporting)
            }

            if transfer.remoteFrames.isEmpty {
                ContentUnavailableView(
                    "No Transferable Files",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("Check the camera's USB CARD READER mode and file filters in Import.")
                )
                .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120, maximum: 168), spacing: 10)], spacing: 10) {
                    ForEach(transfer.remoteFrames) { frame in
                        let item = frame.primary
                        let selected = transfer.selectedItemIDs.contains(item.id)
                        RemoteThumbCell(
                            item: item,
                            hasPairedRaw: frame.raw != nil,
                            thumbImage: transfer.thumbnailImages[item.id],
                            isSelected: selected
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .onTapGesture {
                            guard !transfer.isImporting else { return }
                            toggleRemoteFrame(frame)
                        }
                        .contextMenu {
                            Button(selected ? String(localized: "Deselect") : String(localized: "Select")) {
                                toggleRemoteFrame(frame)
                            }
                            .disabled(transfer.isImporting)

                            Button("Import") {
                                selectOnlyRemoteFrame(frame)
                                transfer.downloadSelected()
                            }
                            .disabled(transfer.isImporting)
                        }
                        .accessibilityLabel(item.name)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .onAppear { transfer.loadThumbnailIfNeeded(for: item) }
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    transfer.downloadSelected()
                } label: {
                    if selectedFramesCount == 0 {
                        Label("Import Selected", systemImage: "arrow.down.circle")
                    } else {
                        Label(
                            String(localized: "Import Selected (\(selectedFramesCount))"),
                            systemImage: "arrow.down.circle"
                        )
                    }
                }
                .buttonStyle(KomaMacInkButtonStyle(compact: true))
                .disabled(selectedFilesCount == 0 || transfer.isImporting)

                Button {
                    transfer.importNew(todayOnly: false)
                } label: {
                    Label("Import All New", systemImage: "square.and.arrow.down.on.square")
                }
                .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
                .disabled(transfer.remoteItems.isEmpty || transfer.isImporting)

                Spacer(minLength: 8)

                Text(importFilterSummary)
                    .font(KomaMacFont.mono(10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .komaMacPaperCard(cornerRadius: 12, padding: 16)
    }

    private func toggleRemoteFrame(_ frame: PhotoFrame<ImportItem>) {
        let wasSelected = transfer.selectedItemIDs.contains(frame.primary.id)
        withAnimation(.snappy(duration: 0.16)) {
            transfer.toggleSelection(frame.primary)
            if let raw = frame.raw, transfer.selectedItemIDs.contains(raw.id) == wasSelected {
                transfer.toggleSelection(raw)
            }
        }
    }

    private func selectOnlyRemoteFrame(_ frame: PhotoFrame<ImportItem>) {
        var ids: Set<String> = [frame.primary.id]
        if let raw = frame.raw {
            ids.insert(raw.id)
        }
        transfer.selectedItemIDs = ids
    }

    // MARK: - Local Library

    private var librarySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            MacSectionHeader(
                "Local Library",
                subtitle: String(localized: "\(transfer.frames.count) frames")
            ) {
                HStack(spacing: 8) {
                    if transfer.isLoadingLibrary {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Button {
                        MacLibraryActions.revealRoot()
                    } label: {
                        Label("Show in Finder", systemImage: "folder")
                    }
                    .buttonStyle(.borderless)
                    .font(.caption.weight(.medium))
                }
            }

            if !transfer.frames.isEmpty {
                filmFilterBar
            }

            if transfer.frames.isEmpty {
                emptyLibraryState
            } else if filteredFrames.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Frames", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No frames match \(selectedFilmFilter ?? "").")
                } actions: {
                    Button("Show All Frames") {
                        withAnimation(.snappy(duration: 0.18)) {
                            selectedFilmFilter = nil
                        }
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, minHeight: 180)
                .komaCard(cornerRadius: 12, padding: 16, bordered: true)
            } else {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(groupedFilteredDays) { section in
                        daySection(section)
                    }
                }
            }
        }
    }

    private var emptyLibraryState: some View {
        VStack(spacing: 12) {
            KomaMacIcon(kind: .photosLibrary, size: 34)
                .foregroundStyle(.secondary.opacity(0.65))

            Text("No Frames Yet")
                .font(KomaMacFont.display(18, weight: .semibold))
                .foregroundStyle(.primary)

            Text("Import from a USB-C camera, SD card, Photos Library, or drop a folder here.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                showingImportPopover = true
            } label: {
                Label("Import…", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(KomaMacInkButtonStyle())
            .disabled(transfer.isImporting)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, minHeight: 260)
        .komaMacPaperCard(cornerRadius: 11, padding: 28)
    }

    private var filmFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                MacEmulsionFilterChip(
                    title: String(localized: "All \(transfer.frames.count)"),
                    isSelected: selectedFilmFilter == nil
                ) {
                    withAnimation(.snappy(duration: 0.18)) {
                        selectedFilmFilter = nil
                    }
                }
                ForEach(availableFilmFilters, id: \.self) { sim in
                    let swatch = FilmEmulsionStyle.swatch(forLabel: sim)
                    MacEmulsionFilterChip(
                        title: sim,
                        stripeColor: swatch.color,
                        isSelected: selectedFilmFilter == sim
                    ) {
                        withAnimation(.snappy(duration: 0.18)) {
                            selectedFilmFilter = selectedFilmFilter == sim ? nil : sim
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func daySection(_ section: DayFrameSection) -> some View {
        let ids = Set(section.frames.map(\.id))
        let allDaySelected = !ids.isEmpty && ids.isSubset(of: transfer.selectedLocalIDs)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(PhotoFormatting.formattedDayTitle(section.day))
                    .font(KomaMacFont.sectionTitle)
                    .foregroundStyle(.primary)
                Text("\(section.frames.count)")
                    .font(KomaMacFont.mono(11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button(allDaySelected ? String(localized: "Deselect Day") : String(localized: "Select Day")) {
                    toggleSelectDay(section)
                }
                .buttonStyle(.borderless)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.accentColor)
                .disabled(transfer.isSavingLocal)
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 210, maximum: 280), spacing: 14)],
                spacing: 14
            ) {
                ForEach(section.frames) { frame in
                    localFrameCell(frame)
                }
            }
        }
    }

    private func localFrameCell(_ frame: LocalFrame) -> some View {
        let isSelected = transfer.selectedLocalIDs.contains(frame.id)
        let isFocused = focusedFrameID == frame.id
        let rafURL: URL? = frame.raw?.url ?? (frame.primary.kind == .raw ? frame.primary.url : nil)
        return MacContactSheetCard(
            photo: frame.primary,
            pairedRaw: frame.raw,
            isSelected: isSelected,
            isFocused: isFocused
        )
        .contentShape(Rectangle())
        .focusable()
        .focused($focusedFrameID, equals: frame.id)
        .focusEffectDisabled()
        .onTapGesture(count: 2) {
            selectSingleFrame(frame)
            lightboxFrame = frame
        }
        .onTapGesture(count: 1) {
            focusedFrameID = frame.id
            let flags = NSEvent.modifierFlags
            if flags.contains(.shift) {
                selectRange(to: frame)
            } else if flags.contains(.command) {
                toggleFrameSelection(frame)
            } else {
                selectSingleFrame(frame)
            }
        }
        .onKeyPress(.space) {
            lightboxFrame = frame
            return .handled
        }
        .onKeyPress(.return) {
            lightboxFrame = frame
            return .handled
        }
        .onKeyPress(.leftArrow) {
            stepSelection(from: frame, delta: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            stepSelection(from: frame, delta: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            stepSelection(from: frame, delta: -3)
            return .handled
        }
        .onKeyPress(.downArrow) {
            stepSelection(from: frame, delta: 3)
            return .handled
        }
        .onKeyPress(.delete) {
            let targets = selectedFrames.isEmpty ? [frame] : selectedFrames
            confirmDeletion(of: targets)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "aA")) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            withAnimation(.snappy(duration: 0.16)) {
                transfer.selectedLocalIDs.formUnion(filteredFrames.map(\.id))
            }
            return .handled
        }
        .draggable(frame.primary.url)
        .accessibilityLabel(frame.primary.fileName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu {
            Button("Inspect") {
                selectSingleFrame(frame)
                commands.isInspectorPresented = true
            }
            Button("Quick Preview") {
                selectSingleFrame(frame)
                lightboxFrame = frame
            }
            if let rafURL {
                Button("Open in RAW Lab") {
                    commands.pendingRawLabURL = rafURL
                    commands.selectedItem = .rawLab
                }
            }
            Divider()
            Button("Reveal in Finder") {
                MacLibraryActions.reveal([frame.primary.url])
            }
            if let raw = frame.raw {
                Button("Reveal RAW in Finder") {
                    MacLibraryActions.reveal([raw.url])
                }
            }
            Button("Copy EXIF & Recipe") {
                MacLibraryActions.copyToPasteboard(PhotoFormatting.recipeSummaryText(for: frame))
            }
            Button("Export…") {
                exportTargets = isSelected && selectedFrames.count > 1 ? selectedFrames : [frame]
                showingExportPicker = true
            }
            Divider()
            Button("Delete from Koma", role: .destructive) {
                let targets = isSelected && selectedFrames.count > 1 ? selectedFrames : [frame]
                confirmDeletion(of: targets)
            }
        }
        .disabled(transfer.isSavingLocal)
    }

    // MARK: - Selection Status Bar

    private var selectionStatusBar: some View {
        let frames = selectedFrames
        let canAct = !frames.isEmpty && !transfer.isSavingLocal
        let hiddenCount = hiddenSelectedCount
        return VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text(frames.count == 1
                         ? String(localized: "1 frame selected")
                         : String(localized: "\(frames.count) frames selected"))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                    if hiddenCount > 0 {
                        Text(String(localized: "(\(hiddenCount) hidden by filter)"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 12)

                Button("Select All") {
                    withAnimation(.snappy(duration: 0.16)) {
                        transfer.selectedLocalIDs.formUnion(filteredFrames.map(\.id))
                        if inspectedFrameID == nil {
                            inspectedFrameID = filteredFrames.first?.id
                        }
                    }
                }
                .buttonStyle(.borderless)
                .disabled(filteredFrames.isEmpty)

                Button("Clear") {
                    clearLocalSelection()
                }
                .buttonStyle(.borderless)

                Divider()
                    .frame(height: 16)

                Button("Export…") {
                    exportTargets = frames
                    showingExportPicker = true
                }
                .buttonStyle(KomaMacInkButtonStyle(compact: true))
                .disabled(!canAct)

                Button("Delete", role: .destructive) {
                    confirmDeletion(of: frames)
                }
                .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
                .disabled(!canAct)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Color.komaMacPaper)
        }
    }

    // MARK: - Selection & File Actions

    private func selectSingleFrame(_ frame: LocalFrame) {
        withAnimation(.snappy(duration: 0.16)) {
            transfer.selectedLocalIDs = [frame.id]
            inspectedFrameID = frame.id
            selectionAnchorID = frame.id
        }
    }

    private func toggleFrameSelection(_ frame: LocalFrame) {
        withAnimation(.snappy(duration: 0.16)) {
            if transfer.selectedLocalIDs.contains(frame.id) {
                transfer.selectedLocalIDs.remove(frame.id)
                if inspectedFrameID == frame.id {
                    inspectedFrameID = transfer.selectedLocalIDs.first
                }
            } else {
                transfer.selectedLocalIDs.insert(frame.id)
                inspectedFrameID = frame.id
                selectionAnchorID = frame.id
            }
        }
    }

    private func selectRange(to target: LocalFrame) {
        let ordered = filteredFrames
        guard let targetIdx = ordered.firstIndex(where: { $0.id == target.id }) else {
            selectSingleFrame(target)
            return
        }
        let anchorID = selectionAnchorID ?? inspectedFrameID ?? transfer.selectedLocalIDs.first
        guard let anchorID, let anchorIdx = ordered.firstIndex(where: { $0.id == anchorID }) else {
            selectSingleFrame(target)
            return
        }
        let range = min(anchorIdx, targetIdx)...max(anchorIdx, targetIdx)
        let ids = ordered[range].map(\.id)
        withAnimation(.snappy(duration: 0.16)) {
            if NSEvent.modifierFlags.contains(.command) {
                transfer.selectedLocalIDs.formUnion(ids)
            } else {
                transfer.selectedLocalIDs = Set(ids)
            }
            inspectedFrameID = target.id
        }
    }

    private func stepSelection(from frame: LocalFrame, delta: Int) {
        let ordered = filteredFrames
        guard let idx = ordered.firstIndex(where: { $0.id == frame.id }) else { return }
        let nextIdx = max(0, min(ordered.count - 1, idx + delta))
        guard nextIdx != idx else { return }
        let nextFrame = ordered[nextIdx]
        focusedFrameID = nextFrame.id
        selectSingleFrame(nextFrame)
    }

    private func clearLocalSelection() {
        withAnimation(.snappy(duration: 0.16)) {
            transfer.selectedLocalIDs.removeAll()
            selectionAnchorID = nil
        }
    }

    private func toggleSelectDay(_ section: DayFrameSection) {
        let ids = Set(section.frames.map(\.id))
        let allSelected = !ids.isEmpty && ids.isSubset(of: transfer.selectedLocalIDs)
        withAnimation(.snappy(duration: 0.16)) {
            if allSelected {
                transfer.selectedLocalIDs.subtract(ids)
            } else {
                transfer.selectedLocalIDs.formUnion(ids)
                if inspectedFrameID == nil {
                    inspectedFrameID = section.frames.first?.id
                }
            }
        }
    }

    private func handleDroppedURLs(_ urls: [URL]) -> Bool {
        guard canStartImport, let first = urls.first else { return false }
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory), isDirectory.boolValue {
            transfer.selectedRoute = .folder
            transfer.importFromFolder(first)
            return true
        }
        transfer.lastError = String(localized: "Drop an SD card volume or folder containing Fujifilm files to import.")
        return false
    }

    private func confirmDeletion(of frames: [LocalFrame]) {
        photosToDelete = frames.flatMap { [$0.primary] + ($0.raw.map { [$0] } ?? []) }
        confirmingDeletion = true
    }

    private func exportFrames(_ frames: [LocalFrame], to folder: URL) {
        let sources = frames.flatMap { [$0.primary.url] + ($0.raw.map { [$0.url] } ?? []) }
        guard !sources.isEmpty else { return }
        transfer.isSavingLocal = true
        Task {
            defer { transfer.isSavingLocal = false }
            let accessed = folder.startAccessingSecurityScopedResource()
            defer { if accessed { folder.stopAccessingSecurityScopedResource() } }
            do {
                let copied = try await Task.detached(priority: .userInitiated) { () -> [URL] in
                    let fm = FileManager.default
                    var out: [URL] = []
                    for source in sources {
                        let stem = source.deletingPathExtension().lastPathComponent
                        let ext = source.pathExtension
                        var destination = folder.appendingPathComponent(source.lastPathComponent)
                        var suffix = 2
                        while fm.fileExists(atPath: destination.path) {
                            let name = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
                            destination = folder.appendingPathComponent(name)
                            suffix += 1
                        }
                        try fm.copyItem(at: source, to: destination)
                        out.append(destination)
                    }
                    return out
                }.value
                clearLocalSelection()
                if !copied.isEmpty {
                    MacLibraryActions.reveal(copied)
                }
            } catch {
                transfer.lastError = error.localizedDescription
            }
        }
    }
}

// MARK: - Unified Import Popover (Sources + Inline Filters)

private struct MacImportPopover: View {
    @ObservedObject var transfer: PhotoTransferService
    let canConnectUSB: Bool
    let onConnectUSB: () -> Void
    let onImportFolder: () -> Void
    let onImportPhotos: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            sourceRow(
                icon: .usbCamera,
                title: String(localized: "USB-C Camera…"),
                subtitle: String(localized: "USB CARD READER mode"),
                shortcut: "⇧⌘I",
                disabled: !canConnectUSB,
                action: onConnectUSB
            )

            sourceRow(
                icon: .sdCard,
                title: String(localized: "SD Card / Folder…"),
                subtitle: String(localized: "Or drag & drop into Library"),
                shortcut: "⇧⌘O",
                disabled: transfer.isImporting,
                action: onImportFolder
            )

            sourceRow(
                icon: .photosLibrary,
                title: String(localized: "Apple Photos Library…"),
                subtitle: String(localized: "Scan Fujifilm photos"),
                shortcut: "⇧⌘P",
                disabled: transfer.isImporting,
                action: onImportPhotos
            )

            Divider()
                .overlay(Color.komaHairline)
                .padding(.vertical, 4)

            HStack {
                Text("Include")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                filterToggleButton(title: "RAW", isOn: $transfer.includeRAW)
                filterToggleButton(title: String(localized: "Movies"), isOn: $transfer.includeMovies)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)

            HStack {
                Text("Scan Limit")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 2) {
                    limitPill(title: "30", value: 30)
                    limitPill(title: "100", value: 100)
                    limitPill(title: String(localized: "All"), value: nil)
                }
                .padding(2)
                .background(Color.komaMacWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
        }
        .padding(8)
        .frame(width: 296)
        .background(Color.komaMacPaper)
    }

    private func sourceRow(
        icon: KomaMacIconKind,
        title: String,
        subtitle: String,
        shortcut: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                KomaMacIcon(kind: icon, isSelected: false, size: 16)
                    .foregroundStyle(.primary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Text(shortcut)
                    .font(KomaMacFont.mono(10))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .background(Color.clear)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }

    private func filterToggleButton(title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(isOn.wrappedValue ? "\(title) ✓" : title)
                .font(KomaMacFont.mono(10, bold: true))
                .foregroundStyle(isOn.wrappedValue ? Color.komaPrimaryButtonFg : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    isOn.wrappedValue ? Color.komaPrimaryButtonBg : Color.komaMacCanvas,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(isOn.wrappedValue ? Color.clear : Color.komaHairline, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
    }

    private func limitPill(title: String, value: Int?) -> some View {
        let isSelected = transfer.lastCountLimit == value
        return Button {
            transfer.lastCountLimit = value
        } label: {
            Text(title)
                .font(KomaMacFont.mono(10, bold: isSelected))
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    isSelected ? Color.komaMacPaper : Color.clear,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }
}
