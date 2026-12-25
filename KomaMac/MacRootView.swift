//
//  MacRootView.swift
//  KomaMac
//
//  Native macOS NavigationSplitView shell uniting Transfer, Recipes, RAW Lab,
//  and Film Stats with a trailing PhotoInspectorContent pane and crisp keyboard
//  and drag-and-drop workflows.
//

import AppKit
import FujiKit
import SwiftUI
import UniformTypeIdentifiers

struct MacRootView: View {
    @ObservedObject var transfer: PhotoTransferService
    @ObservedObject var studio: CameraStudioService
    var commands: MacAppCommandsState

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            ZStack {
                switch commands.selectedItem {
                case .transfer:
                    MacTransferView(transfer: transfer, studio: studio, commands: commands)
                case .recipes:
                    MacRecipesView(studio: studio, commands: commands)
                case .rawLab:
                    MacRawLabView(studio: studio, transfer: transfer, commands: commands)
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

            Section("Sources") {
                let isConnectingUSB = transfer.wifiPhase.isBusy || studio.isConnectingUSB || studio.isConnectingRawConv
                if isConnectingUSB {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(Color.komaWaiting)
                            .frame(width: 17, height: 17)
                        Text("Connecting USB-C…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Button("Cancel") {
                            cancelActiveUSBConnection()
                        }
                        .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
                    }
                } else {
                    sidebarSourceRow(
                        title: String(localized: "USB-C Camera"),
                        icon: .usbCamera,
                        isLive: transfer.wifiPhase.isConnected || studio.isUSBConnected || studio.rawConvCameraInfo != nil
                    ) {
                        commands.selectedItem = .transfer
                        commands.pendingConnectUSB = true
                    }
                    .disabled(transfer.isImporting)
                }

                sidebarSourceRow(
                    title: String(localized: "SD Card / Folder…"),
                    icon: .sdCard,
                    isLive: false
                ) {
                    commands.selectedItem = .transfer
                    commands.pendingImportFolder = true
                }
                .disabled(transfer.isImporting || transfer.wifiPhase.isBusy)

                sidebarSourceRow(
                    title: String(localized: "Photos Library"),
                    icon: .photosLibrary,
                    isLive: false
                ) {
                    commands.selectedItem = .transfer
                    commands.pendingImportPhotos = true
                }
                .disabled(transfer.isImporting)
            }
        }
        .listStyle(.sidebar)
        .animation(KomaMacMotion.panel, value: transfer.wifiPhase.isBusy)
        .animation(KomaMacMotion.panel, value: studio.isConnectingUSB)
        .animation(KomaMacMotion.panel, value: studio.isConnectingRawConv)
        .animation(KomaMacMotion.panel, value: transfer.isImporting)
        .navigationSplitViewColumnWidth(min: 204, ideal: 228, max: 264)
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
        case .transfer: .transfer
        case .recipes: .recipes
        case .rawLab: .rawLab
        case .filmStats: .filmStats
        }
    }

    private func sidebarSourceRow(
        title: String,
        icon: KomaMacIconKind,
        isLive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                KomaMacIcon(kind: icon, isSelected: isLive, size: 16)
                    .foregroundStyle(isLive ? Color.primary : Color.secondary)
                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if isLive {
                    Circle()
                        .fill(Color.komaActive)
                        .frame(width: 6, height: 6)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().overlay(Color.komaHairline)
            if transfer.isImporting {
                CameraImportProgress(transfer: transfer, embedded: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            } else {
                let status = hardwareStatus
                HStack(spacing: 8) {
                    MacStatusLED(tint: status.tint, label: status.label, isBusy: status.isBusy)
                    Spacer(minLength: 4)
                    if status.isBusy && (transfer.wifiPhase.isBusy || studio.isConnectingUSB || studio.isConnectingRawConv) {
                        Button("Cancel") {
                            cancelActiveUSBConnection()
                        }
                        .buttonStyle(KomaMacSubtleButtonStyle(compact: true))
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private var hardwareStatus: (tint: Color, label: String, isBusy: Bool) {
        if case .connected(let name, _) = transfer.wifiPhase {
            let model = PhotoFormatting.displayCameraName(name) ?? name
            return (.komaActive, model, false)
        }
        if transfer.wifiPhase.isBusy {
            return (.komaWaiting, String(localized: "Connecting USB-C…"), true)
        }
        if studio.isUSBConnected {
            return (.komaActive, studio.usbCameraDisplayLabel ?? String(localized: "Camera Linked"), false)
        }
        if let info = studio.rawConvCameraInfo {
            let label = info.firmware.isEmpty ? info.model : "\(info.model) · fw \(info.firmware)"
            return (.komaActive, label, false)
        }
        if studio.isConnectingRawConv || studio.isConnectingUSB {
            return (.komaWaiting, String(localized: "Linking USB-C…"), true)
        }
        return (.secondary, String(localized: "No Camera Connected"), false)
    }
}

// MARK: - Transfer & Library Workspace

private struct MacTransferView: View {
    @ObservedObject var transfer: PhotoTransferService
    @ObservedObject var studio: CameraStudioService
    @Bindable var commands: MacAppCommandsState

    @State private var showingFolderPicker = false
    @State private var showingExportPicker = false
    @State private var exportTargets: [LocalFrame] = []
    @State private var selectedFilmFilter: String? = nil
    @State private var inspectedFrameID: String? = nil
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
        .navigationTitle("Transfer")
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
            "Transfer",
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
        }
    }

    private func consumePendingTransferCommands() {
        if commands.pendingConnectUSB {
            commands.pendingConnectUSB = false
            if canStartImport {
                transfer.selectedRoute = .usb
                transfer.connectUSB()
            }
        }
        if commands.pendingImportFolder {
            commands.pendingImportFolder = false
            if canStartImport {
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

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                transfer.selectedRoute = .photos
                transfer.importFromPhotosLibrary()
            } label: {
                Label("Read Photos", systemImage: "photo.on.rectangle.angled")
            }
            .help("Scan Fujifilm photos and Koma album from Photos Library (⇧⌘P)")
            .disabled(!canStartImport)

            if phase.isBusy {
                Button {
                    transfer.cancelActiveOperation()
                } label: {
                    Label("Cancel USB-C", systemImage: "xmark.circle")
                }
                .help("Cancel USB-C connection attempt")
            } else {
                Button {
                    transfer.selectedRoute = .usb
                    transfer.connectUSB()
                } label: {
                    Label("Import Camera / Card", systemImage: "cable.connector")
                }
                .help("Connect a Fujifilm camera in USB CARD READER mode (⇧⌘I)")
                .disabled(!canStartImport)
            }

            Button {
                showingFolderPicker = true
            } label: {
                Label("Import Folder", systemImage: "folder")
            }
            .help("Choose a mounted SD card or folder of Fujifilm files (⇧⌘O)")
            .disabled(!canStartImport)

            Button {
                transfer.reloadLibrary()
            } label: {
                Label("Reload", systemImage: "arrow.clockwise")
            }
            .help("Reload Koma Library (⌘R)")
            .disabled(transfer.isLoadingLibrary)

            if !selectedFrames.isEmpty {
                Button {
                    exportTargets = selectedFrames
                    showingExportPicker = true
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .help("Export selected frames including paired RAW files (⇧⌘E)")
                .disabled(transfer.isSavingLocal)

                Button(role: .destructive) {
                    confirmDeletion(of: selectedFrames)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .help("Delete selected frames from Koma")
                .disabled(transfer.isSavingLocal)
            }
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                commands.isInspectorPresented.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .help("Toggle Inspector (⌘⌥I)")
        }
    }

    // MARK: - Import Status & Sources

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
        let title = transfer.selectedRoute == .usb
            ? String(localized: "Connecting USB Camera")
            : String(localized: "Connecting Camera")
        return HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .tint(Color.komaWaiting)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(transfer.statusMessage ?? String(localized: "Waiting for the camera…"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button("Cancel") {
                transfer.cancelActiveOperation()
            }
            .buttonStyle(.bordered)
        }
        .komaMacPaperCard(cornerRadius: 10, padding: 16)
    }

    // MARK: - Connected Camera Gallery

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
            MacSectionHeader(LocalizedStringKey(cameraName), subtitle: countSummary) {
                HStack(spacing: 8) {
                    Button(allSelected ? String(localized: "Clear Selection") : String(localized: "Select All")) {
                        if allSelected { transfer.clearSelection() } else { transfer.selectAllRemote() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(transfer.isImporting || transfer.remoteItems.isEmpty)

                    Button("Disconnect") {
                        transfer.disconnectCamera()
                    }
                    .buttonStyle(.bordered)
                    .disabled(transfer.isImporting)
                }
            }

            if transfer.remoteFrames.isEmpty {
                ContentUnavailableView(
                    "No Transferable Files",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("Check the camera's USB CARD READER mode and file filters in Settings (⌘,).")
                )
                .frame(maxWidth: .infinity, minHeight: 160)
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
                .buttonStyle(KomaMacInkButtonStyle())
                .disabled(selectedFilesCount == 0 || transfer.isImporting)

                Button {
                    transfer.importNew(todayOnly: false)
                } label: {
                    Label("Import All New", systemImage: "square.and.arrow.down.on.square")
                }
                .buttonStyle(KomaMacSubtleButtonStyle())
                .disabled(transfer.remoteItems.isEmpty || transfer.isImporting)

                if selectedFilesCount > 0 && selectedFramesCount != selectedFilesCount {
                    Text("\(selectedFilesCount) files selected")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .komaCard(cornerRadius: 12, padding: 16, bordered: true)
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
                "Library",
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
        VStack(spacing: 14) {
            KomaMacIcon(kind: .photosLibrary, size: 34)
                .foregroundStyle(.secondary.opacity(0.65))

            Text("No Frames Yet")
                .font(KomaMacFont.display(18, weight: .semibold))
                .foregroundStyle(.primary)

            HStack(spacing: 10) {
                Button("Scan Photos Library") {
                    transfer.selectedRoute = .photos
                    transfer.importFromPhotosLibrary()
                }
                .buttonStyle(KomaMacInkButtonStyle())

                Button("Import Folder…") {
                    showingFolderPicker = true
                }
                .buttonStyle(KomaMacSubtleButtonStyle())

                Button("Connect USB-C Camera") {
                    transfer.selectedRoute = .usb
                    transfer.connectUSB()
                }
                .buttonStyle(KomaMacSubtleButtonStyle())
            }
            .disabled(!canStartImport)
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
            if NSEvent.modifierFlags.contains(.command) {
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
        }
        if !commands.isInspectorPresented {
            commands.isInspectorPresented = true
        }
    }

    private func toggleFrameSelection(_ frame: LocalFrame) {
        var shouldShowInspector = false
        withAnimation(.snappy(duration: 0.16)) {
            if transfer.selectedLocalIDs.contains(frame.id) {
                transfer.selectedLocalIDs.remove(frame.id)
                if inspectedFrameID == frame.id {
                    inspectedFrameID = transfer.selectedLocalIDs.first
                }
            } else {
                transfer.selectedLocalIDs.insert(frame.id)
                inspectedFrameID = frame.id
                shouldShowInspector = true
            }
        }
        if shouldShowInspector && !commands.isInspectorPresented {
            commands.isInspectorPresented = true
        }
    }

    private func clearLocalSelection() {
        withAnimation(.snappy(duration: 0.16)) {
            transfer.selectedLocalIDs.removeAll()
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
